# 动态音源导入与规范

> `sources.json` 是 Muziko 声明式动态音源引擎（`server/source/`）的统一配置文件，驱动全部在线音乐（`online`）、播客（`podcast`）与电台（`radio`）能力。  
> 配套文档：[产品定位](./PRODUCT.md) · [系统架构](./ARCHITECT.md) · [数据规范](./CONTRACT.md) · [设计规范](./DESIGN.md) · [插件扩展](./PLUGIN.md) · [安全说明](./SECURITY.md)

## 1. 文件加载、热重载与生效规则

### 1.1 加载优先级与回退

1. 启动时优先读取 `<dataDir>/muziko.src`；
2. 文件不存在时，回退至编译期嵌入的内置 `sources.json`（使用 `-tags no_sources` 编译时内置配置为空对象 `{}`）；
3. 若 `<dataDir>/muziko.src` 存在但解析或校验失败，回退至内置配置并返回错误；
4. 磁盘配置中若包含 `include` 或 `import`，启动时以 10 秒超时展开引用（非严格模式：单条引用失败打印 `[WARN]` 并跳过，不阻断启动）。

### 1.2 运行期热重载与天书（裸 Base16384 压缩）

- **统一入口**：在 Web 或任意原生客户端（Apple / Android / Linux / Windows）的「曲库」搜索框中输入配置并点击**搜索 / 回车**，统一走 `POST /rpc/library`（原生端走 C-ABI `library`，请求体上限 1 MB；不做多余首尾空白裁剪，请勿在配置前后多带空格）。
- **严格分流顺序**（仅 `offset == 0` 时生效）：
  1. `http://` / `https://` 开头 → 显式命中**远程配置地址**（经 `SafeProxyHTTPClient` 校验，拦截本机回环与云元数据，超时 12 秒，体积上限 4 MB）；
  2. `{` 开头且 `}` 结尾 → 显式命中**纯 JSON 对象**；
  3. 常规曲库搜索 → 有结果直接返回；仅当搜索结果为空（`total == 0 && q != ""`）时，静默尝试按**天书（裸 Base16384 压缩串）**解码（O(1) UTF-8 长度与尾标快拒）；解码出合法 JSON 对象即触发热重载，失败则正常返回空列表。
- **天书（裸 Base16384）压缩规范**（`server/source/base16384.go`）：
  - 编码链：原始 JSON → Raw Deflate（RFC 1951，`flate.BestCompression`）→ Base16384（每 7 字节映射为 4 个 `U+4E00..U+8DFF` 汉字；尾部 1–6 余数字节按 `(rem*8+13)/14` 个汉字 + 1 个尾标 `U+3D01..U+3D06`），输出无前缀、无括号的单行汉字天书；
  - 解压上限 **1 MB**（`io.LimitReader` 防 Zip 炸弹），且解压结果首字节必须为 `{`；
  - 可通过命令行 `muziko --encode <file|json>` / `muziko --decode <code>` 或 Go 包 `source.EncodeCompressedSources` / `DecodeCompressedSources` 编解码。
- **追加合并与覆盖规则**：
  - 输入为 `{}` → 清空全部动态音源（仅保留本地曲库）；
  - 输入显式声明了 `include` 或 `import` → 以声明的基线整份覆盖落盘（严格模式，任一引用失败即阻断）；
  - 未声明 `include`/`import` 的非空配置 → **默认追加合并**至当前 `<dataDir>/muziko.src`（首次无磁盘文件时自动附带 `"include": ["builtin"]`），连续导入多个单源扩展不会互相冲掉。
- **落盘与响应**：
  - 校验通过后以 `0600` 权限原子写入 `<dataDir>/muziko.src`，并立即替换内存中的在线、电台、播客注册表与缓存；
  - 成功时**仅返回 `{"health": ...}`**，各端按响应中是否存在 `health` 对象识别热重载并刷新页签与缓存；
  - 多令牌模式下仅主权限（第 1 个令牌）允许修改（只读成员返回 `403`）。

### 1.3 页签顺序（`order`）

全端固定「曲库」在首位、「我的」在末位，中间动态模块默认按 `online → podcast → radio` 排列（空模块自动隐藏），并经 `/rpc/health` 的 `sources` 数组下发。如需自定义页签顺序，在顶层显式声明可选字段 `order`（例如 `["radio","podcast","online"]` 或只写要前置的 `["radio"]`）；未写 `order` 的单模块追加严格保持既有页签顺序不变。

## 2. 顶层结构与组合继承

```json
{
  "include": ["builtin", "https://your-host.invalid/live.json"],
  "import": ["https://your-host.invalid/snapshot.json", "./extra.json"],
  "order": ["online", "podcast", "radio"],
  "headers": {
    "User-Agent": "Mozilla/5.0 ..."
  },
  "online": [],
  "podcast": [],
  "radio": []
}
```

### 2.1 顶层字段表

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `include` | `string[]` | 否 | 动态引用列表；热重载时原样保留在落盘文件中，每次启动自动重新拉取展开 |
| `import` | `string[]` | 否 | 静态导入列表；热重载时在落盘前立即展开合并并移除该字段（离线生效）；手编磁盘文件含 `import` 时启动同样会展开 |
| `order` | `string[]` | 否 | 可选页签顺序（`online`/`podcast`/`radio`），声明后覆盖既有顺序，省略则保持默认或既有顺序 |
| `headers` | `map[string]string` | 否 | 全局默认请求头，应用于所有子源请求，可被单源或单步 `headers` 覆盖 |
| `online` | `OnlineSource[]` | 否 | 在线音乐源列表 |
| `podcast` | `PodcastSource[]` | 否 | 播客子源列表 |
| `radio` | `RadioSource[]` | 否 | 电台子源列表 |

空文件或纯空白内容会被解析为空配置 `{}`；非空内容顶层必须是 JSON 对象（以 `{` 开头）。

### 2.2 `include` / `import` 引用与合并规则

- **支持的引用目标**：`"builtin"`（内置默认配置）、`http(s)://...`（远程 JSON，受 4 MB / 12 秒与代理安全校验约束）以及本地路径（绝对路径或相对 `<dataDir>` 的路径）。
- **递归与防环**：支持嵌套引用，最大递归深度 3 层；引擎按规范化路径/URL 记录 visited 集合自动防循环。
- **合并顺序与任意插队**：`include` → `import` → 当前文件自身。`headers` 浅合并（后者覆盖同名键）；`order` 仅在当前文件显式声明时覆盖，否则保留基础配置顺序；`online`/`radio`/`podcast` 按**当前文件顺序优先**，未提及的基础配置接在后面，写 `{"en": "PICK"}` 空壳条目会自动复用基础配置中的同名完整源实现任意插队。

### 2.3 统一标识校验（`en` / `name`）

- 每个子源必须提供非空 `en`，直接作为音源 ID（推荐 4 位大写字母，如 `NTES`、`TXQQ`、`PICK`、`CAST`、`LIVE`）；
- 同一模块（`online`/`radio`/`podcast`）内，`en` 不区分大小写不可重复；
- `name` 用于默认/中文界面展示，省略时回退 `en`；英文界面（`lang=en`）优先展示 `en`。

## 3. 模板表达式、路径查询与管道

所有动态规则均基于 `server/source/expr.go` 的统一求值引擎。

### 3.1 JSON 路径查询（`QueryPath`）

| 语法 | 含义 | 示例 |
| --- | --- | --- |
| `$` | 指向 JSON 根节点（适用于根部即为数组的响应） | `"list": "$"` |
| `a.b.c` | 嵌套对象字段访问 | `"data.song.list"` |
| `arr[0]` / `[0]` | 数组下标访问（支持根数组下标） | `"data[0].url"`、`"[0]"` |
| `[*]` | 遍历数组提取子字段；转字符串时以中文顿号「、」拼接 | `"artists[*].name"` |
| `[*][*]` | 二维数组扁平化展开 | `"songResultData.resultList[*][*]"` |
| `a \|\| b \|\| c` | 备选路径，取首个非 nil 且非空数组/非空字符串的值 | `"OriSongName \|\| SongName"` |

### 3.2 模板插值与字段求值

- **模板插值（`ExpandTemplate`）**：用于 `url`、`headers`、`query`、`body`、`qrUrl` 以及含 `{` 的 `map`/`pick`/`save` 规则。支持嵌套花括号（如 `{req_0.data.midurlinfo[0].purl|prefix:{req_0.data.sip[0]|or:https://aqqmusic.tc.qq.com/}}`）、`{md5:...}`（先递归展开内部模板，再计算小写 32 位 MD5）及 `cookie:KEY`（按大小写不敏感从 `cookie` 变量提取键值）。
- **字段求值（`EvalField`）**：用于 `map`、`pick`、`save`、`state`、`trial`、`joinIds`。若包含 `{` 则走 `ExpandTemplate`；否则按顶层 `|` 拆分管道（忽略 `||` 与 `{}` 内部的 `|`），首段按 `cookie:KEY` → 运行时变量 `vars` → JSON 路径 `data` 依次查找。若首段不含 `.`、`[`、`]`、`|`，不以 `cookie:` 开头，且不在 `vars` 与 `data` 顶层键中，则直接视为字面量常量（如 `"album": "哔哩"`、`"codec": "MP3"`）。
- **JSON Body 数字转换（`ExpandBody`）**：对象/数组中的字符串会递归展开；当字符串整体为单个 `{var|int}`（以 `{` 开头、`|int}` 结尾且仅含一对花括号）时，自动序列化为 JSON 整数 `int64`（如 `"topId": "{bid|int}"`）。

### 3.3 内置管道（Pipe）一览

| 管道 | 参数 | 行为说明 |
| --- | --- | --- |
| `upper` / `lower` | 无 | 转为全大写 / 全小写 |
| `https` | 无 | `//` 开头补 `https:`，`http://` 升级为 `https://` |
| `text` | 无 | 移除 HTML 标签、反转义实体并压缩多余空白 |
| `digits` | 无 | 仅保留 0–9 数字字符 |
| `int` | 无 | 按浮点数解析并截断为 `int64`，空或非法返回 0 |
| `ms` / `sec` | 无 | 毫秒 / 秒转 `MM:SS`（`<= 0` 返回空） |
| `dur` | 无 | 将 `m:s` 补零规范为 `MM:SS` |
| `b64` | 无 | 标准 Base64 解码为 UTF-8 文本 |
| `url` | 无 | URL Query 百分号编码（`url.QueryEscape`） |
| `hash33` / `gtk` | 无 | `h = (h * 33 + c) & 0x7fffffff`（初始值分别为 0 / 5381，用于 QQ 扫码与 OAuth） |
| `kwsecret` / `kwsecret:<key>` | 可选键名 | 计算酷我 Web 端 `Secret` 防爬请求头（缺省键名为 `Hm_Iuvt_cdb524f42f23cer9b268564v7y735ewrq2324`） |
| `qparam:<key>` | 参数名 | 解析当前 URL 并提取指定查询参数值 |
| `lrc` | 无 | 将 `[{time, lineLyric}]` 数组格式化为标准 `[MM:SS.xx]` 歌词 LRC |
| `trim:<prefix>` | 前缀 | 去除开头指定前缀（`strings.TrimPrefix`） |
| `prefix:<str>` | 前缀 | 值为空或已是 `http(s)://` 时原样返回；否则去开头 `/` 后拼接前缀 |
| `suffix:<str>` | 后缀 | 值为空返回空；否则追加后缀 |
| `or:<fallback>` | 兜底值 | 当前值去空白为空时返回 `<fallback>`（支持嵌套 `{...}`） |
| `bool:<val>` | 真值输出 | 当前值去空白非空时返回 `<val>`，否则返回空 |
| `replace:<old>:<new>` | 旧串与新串 | 全局替换（按首个 `:` 分隔） |
| `size:<val>` | 尺寸值 | 将 `{size}` 替换为 `<val>`（常用于封面 URL） |
| `before:<sep>` | 分隔符 | 截取首个 `<sep>` 前的子串并去空白；未命中返回空 |
| `after:<sep>` | 分隔符 | 截取首个 `<sep>` 后的子串并去空白；未命中返回原串 |
| `map:<k1=v1,...>` | 键值表 | 按逗号分隔的 `k=v` 做精确映射；未命中返回原值 |

### 3.4 内置运行时变量

| 作用域 | 变量名 | 说明 |
| --- | --- | --- |
| 全局基础 | `ts` / `tsSec` / `uuid` / `cookie` | 毫秒时间戳 / 秒时间戳 / UUID v4 / 当前音源 Cookie |
| 镜像节点 | `host` | URL 含 `{host}` 且配置了 `hosts` 时为当前尝试节点（已去末尾 `/`） |
| `init` 缓存 | 自定义键 | `init.save` 保存的变量，在 `ttl` 有效期内注入后续所有在线操作 |
| 在线 `search` | `q` / `limit` / `offset` / `page` | 关键词 / 条数（1–30） / `"0"` / `"1"` |
| 在线 `boards` | `bid` / `limit` / `offset` / `page` / `page0` | 榜单 id / 条数（1–100） / 偏移 / 1 基页码 / 0 基页码 |
| 在线 `playlists` | `limit` / `offset` / `page` / `page0` / `q` / `uid` / `id` / `pid` / `ids` / `name` / `rids` / `ridsJson` | `list`/`search`/`user` 用分页 + `q`（搜索词）/`uid`（留空时自动由 `ops.profile` 补齐）；`detail` 用 `id`/`pid` + 分页 + `ids`（`joinIds`/`joinFormat` 拼接，逐条映射时移除 `id` 避免覆盖曲目字段），可在 `save` 中写入 `pl_name`/`pl_pic`/`pl_creator`/`pl_count`/`pl_desc` 回填歌单摘要；`create` 用 `name`；`add` 用 `pid`/`rids`/`ridsJson`（单批最多 50 首） |
| 在线取链/词/图 | `rid` + `state` 变量 | 曲目 ID 及 `state` 缓存变量；`url` 额外注入 `qval`、`qhash`；`lyric` 在有元数据时注入 `q` |
| 扫码登录 `qr` | `save` 变量 + Cookie 键 + `_location` | 每步保存的变量、CookieJar/响应 Cookie 同名键、HTTP `Location` 响应头 |
| 电台动态操作 | `country` / `tag` / `tagName` / `limit` / `page` / `q` | 2 位大写国家码（或空） / 分类 ID / 分类名 / 条数 / `"1"` / 搜索词 |
| 播客动态操作 | `country` / `tag` / `limit` / `q` / `ids` | 2 位小写国家码（默认 `"cn"`） / 分类 ID / 条数 / 搜索词 / `joinIds` 逗号串 |

## 4. HTTP 请求、校验与签名机制

### 4.1 请求组装与默认行为

- **请求头合并**：按 顶层 `headers` → 单源 `headers` → 单操作/单步 `headers` 依次覆盖，均支持模板展开，空值自动省略。
- **HTTP 方法**：`method` 省略时，有 `body` 默认 `POST`，否则默认 `GET`。
- **查询参数（`query`）**：值经模板展开后，去空白为空字符串的参数自动省略。
- **请求体（`body`）**：字符串按 `ExpandTemplate` 展开，未设 `Content-Type` 时自动补 `application/x-www-form-urlencoded`；对象/数组按 `ExpandBody` 展开并 JSON 序列化，未设 `Content-Type` 时自动补 `application/json; charset=utf-8`。
- **Cookie 注入（`cookie: true`）**：已保存会员 Cookie 且请求头未显式指定 `Cookie` 时自动注入。
- **原始响应（`raw: true`）**：常规在线操作中跳过 JSON 解析并返回去空白文本；在扫码登录 `qr` 的 `create`/`after` 步骤中，`raw: true` 复用为禁止自动跟随 3xx 重定向，以便从 `_location` 提取重定向参数（如 OAuth code）。
- **响应校验与限制（`ok`）**：默认超时 10 秒，响应体上限 4 MB，HTTP `>= 400` 判定失败。`ok` 为 `map[string]any`，键支持点路径（如 `{"req_0.code": 0, "data.isLogin": true}`），全部键值匹配方视为成功；在线源可在源级声明默认 `ok`，供同源全部非 `raw` 操作及步骤继承（单步显式声明时覆盖）。
- **镜像故障转移（`hosts`）**：当请求 URL 含 `{host}` 且配置了 `hosts` 时，按顺序逐节点尝试，首个成功即返回。

### 4.2 外部签名钩子（在线源 `sign`）

当在线源配置了 `sign` URL 时，上游请求发出前会调用该签名服务（超时 5 秒，允许本机回环）：

1. 若存在请求体且未设 `X-SS-STUB`，自动计算请求体大写 MD5 写入 `X-SS-STUB`；
2. `POST` 发送 JSON：`{ "url", "method", "body", "headers", "ts_ms" }`；
3. 响应（最大 1 MB）需返回 HTTP 2xx 与 `{ "ok": true, "error": "", "url": "...", "query": {...}, "body": "...", "headers": {...} }`，其中 `url`/`query`/`headers` 按非空回写（`Host` 头同步更新 `req.Host`），`body` 字段存在即覆盖请求体（含空串）；签名失败或 `ok != true` 直接阻断请求。完整协议示例见 [插件扩展](./PLUGIN.md#31-外部签名服务sign)。

### 4.3 内置参数签名（`SignSpec`，用于扫码流程）

扫码步骤（`create`/`poll`/`after`）与常规操作（`profile`/`playlists`）均支持 `"sign": { "salt": "...", "param": "signature" }`（`param` 默认 `"signature"`）：移除 `param` 后将所有 Query 参数按键名 ASCII 升序拼为 `k1=v1k2=v2...`（POST 时附加请求体），计算 `md5(salt + 拼接串 + salt)`（小写十六进制）并写回 `param`。

## 5. 在线音乐源（`online[]`）

### 5.1 源级字段

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `en` / `name` | `string` | `en` 必填 | 唯一英文标识与展示名 |
| `solo` / `cross` / `loose` | `bool` | 否 | 排除在「全部」聚合搜索外 / 优先跨源兜底完整曲 / 跨源匹配与查词查封面时省略歌手名 |
| `remote` | `string` | 否 | 远程适配服务基址（逃生通道）：`search`/`url` 直接调用 `GET <remote>/search` 与 `GET <remote>/url`（协议详情见 [插件扩展](./PLUGIN.md#32-远程音源适配器remote)） |
| `sign` | `string` | 否 | 外部签名服务 URL（见 4.2 节） |
| `hosts` | `string[]` | 否 | 备用 CDN / 镜像节点：用于 `{host}` 故障转移、直链 403 自动换节点探测及 `play` 头匹配 |
| `headers` / `play` | `map[string]string` | 否 | 源级默认请求头 / 播放、代理与下载时附加的防盗链请求头（如 `Referer`、`Origin`） |
| `ok` | `map[string]any` | 否 | 源级默认响应校验规则，供各非 `raw` 操作及步骤继承，单步显式配置时覆盖 |
| `login` | `LoginSpec` | 否 | 会员 Cookie 授权、WebView 拦截与扫码登录配置 |
| `init` | `InitSpec` | 否 | 初始化请求（`url`/`method`/`headers`/`query`/`ok`/`save`/`ttl`，`ttl` 默认 3600 秒，失败冷却 10 秒） |
| `ops` | `object` | 否 | 操作定义：`search`、`url`、`lyric`、`pic`、`profile`、`boards`、`playlists` |

### 5.2 账号与扫码登录（`login`）

- **基础字段**：`url`（桌面/WebView 登录页）、`mobileUrl`（可选移动端登录页）、`keys`（保留提取的 Cookie 键白名单，兼容纯值、整段 Cookie、Copy as cURL 与酷狗 `KuGoo=KugooID=...&t=...`）、`need`（必需键列表，支持 `a|b` 任选，缺省取 `keys[0]`）、`hint`（手动粘贴提示，缺省按域名与 `need` 自动生成）。
- **扫码登录（`login.qr`）**：
  - `create`（`StepSpec`）：支持返回 JSON（配合 `save` 与 `qrUrl` 由服务端编码 PNG）、直出 `data:image/(png|jpeg|jpg|gif);base64,...` 图片，或直接返回二进制 PNG；
  - `qrUrl`（`string`）：二维码内容模板，缺省取 `create.save` 中的 `qrUrl`；
  - `poll`（`QRPollSpec`）：轮询配置，含 `url`/`method`/`headers`/`query`/`body`/`sign`、`status`（状态码路径）、`message`（文案路径）、`wait`/`scanned`/`expired`/`failed`/`ok`（各状态码数组）、`save`、`after`（确认登录后串行执行的收口步骤，设 `raw: true` 可禁重定向读 `_location`）、`cookie`（响应体 Cookie 路径，自动 URL 解码）、`cookieMap`（显式组装 `k=v`）。会话有效期 5 分钟（返回 `expiresIn: 180`），最多保留 32 个并发会话，自动兼容腾讯 `ptuiCB(...)` 响应。

### 5.3 操作定义（`ops`）

- **`ops.search`**：包含 `list`（曲目数组路径）、`map`（`title`/`rid` 必填，`artist`/`album`/`pic`/`duration`/`tier` 可选）、`state`（按 `rid` 缓存供取链/歌词复用，单源上限 1500 条，缺失时取链自动重搜恢复）、`tiers`（`tier` 原始值到徽标的映射；值以 `!` 开头表示不可通过会员 Cookie 解锁，如 `"4": "!数字专辑"`；`"*"` 为兜底通配；空值或 `"0"` 为免费）。
- **`ops.url`**：支持单步（`url` + `pick`/`raw` + 可选 `fallback`）或多步（`steps` + `save`）。`trial` 命中非空且已配置 Cookie 时将令牌标为 `invalid`；`qualities` 定义各音质降级列表（请求音质自动归一化：`flac` → `lossless`、`high` → `320k`、`standard` → `128k`，回退 `""`），每项支持 `"qval"` 或 `"qval:qhash"` 拆分注入；未登录时若配置了 `anon` 则优先使用 `anon`。`fallback` 自动继承 `op.cookie`。
- **`ops.lyric` / `ops.pic`**：`lyric` 支持单步（`pick`/`raw`）或多步 `steps`；`pic` 支持单步 `pick` 或 `raw`（纯文本封面地址），仅在曲目元数据缺少有效封面时调用并回写内存缓存。
- **`ops.profile`**：已配置 Cookie 时拉取会员资料（默认透传 Cookie，无需手写 `cookie: true`），`map` 支持 `name`/`avatar`/`uid`/`tier`，配合 `tiers` 映射会员称号。
- **`ops.boards`**：含 `static`（支持紧凑 `"id:name"` 字符串或 `[{id, name}]` 对象双格式，对外 ID 为 `<en>-<id>`）、`page`（是否分页）、`slice`（全量返回后由引擎本地切片）、`search`（`true` 时直接以 `bid` 调 `ops.search`）及常规拉取字段。`map` 按键逐项继承 `ops.search.map`（仅需覆写差异键）；`state`/`tiers` 缺省时自动继承 `ops.search.state`/`tiers`。
- **`ops.playlists`**：声明式在线歌单能力，含 `name`（可选，自定义发现页官方歌单广场入口名，省略时默认为 `<源名>歌单`）、`mine`（可选，自定义「我的」页云歌单胶囊名，省略时默认为 `<源名>歌单`）、`readonly`（可选布尔值，设为 `true` 时关闭全部歌单写回能力，未配写规则亦自动只读）、`map`（可选，歌单摘要默认映射，供 `list`/`search`/`user` 继承与局部覆盖）、`list`（歌单广场）、`search`（歌单关键词搜索）、`user`（登录账号云端歌单，默认透传 Cookie，支持 `{uid}` 变量与 `steps` 多接口合并去重）、`detail`（单步或两步拉取；曲目字段按 `search → boards → detail` 逐级合并继承，步骤支持 `slice: true` + `joinIds` + `joinFormat` 对全量曲目 ID 切片分批拉取）、`resolve`（`shortHosts` 短链域名白名单与 `pattern` 歌单 ID 正则）、`create` 与 `add`（单向手动推送本地歌单/音乐收藏/曲库目录到平台，默认透传 Cookie，支持 `{name}` / `{pid}` / `{rids}` / `{ridsJson}` / `{rid}` / `{items}`，以及 `create.save` 保存附加标识、`add.item` 曲目对象数组模板与 `add.batch` 单批上限）。此外，音源顶层可声明默认 `ok` 供各非 `raw` 接口继承，字符串 `body` 未指定 `Content-Type` 时自动补 `application/x-www-form-urlencoded`。声明后服务端自动在官方榜单胶囊末尾追加歌单入口（`kind: "playlists"`），并在 `/rpc/health` 下发 `hasPlaylists` / `hasUserPlaylists` / `canExportPlaylist`。

## 6. 电台子源（`radio[]`）

### 6.1 源级字段

包含 `en`、`name`、`region`（是否动态地区）、`regions`（静态地区码列表，非空自动启用地区下拉）、`base`（精选相对 URL 基础前缀）、`hosts`（`{host}` 镜像节点）、`groups`（静态精选分组）、`group`（动态分类）、`countries`（动态地区）、`boards`（动态榜单）、`search`（动态搜索）。

### 6.2 静态精选（`groups[]`）与动态发现（`FeedOpSpec`）

- **静态精选 `groups`**：每组含 `name`、`items` 及可选组级默认值：`base`（覆盖源级）、`country`（默认 `"CN"`）、`src`（默认 `en`）、`codec`（按 URL 含 `mp3`/`aac`/`ogg`/`opus` 推断，兜底 `"MP3"`）、`br`（默认 64）。每条 `item` 需提供 `name` 与 `url`（非 `http(s)://` 自动拼接 `base`，按 URL 去重），可选 `pic`/`tags`/`country`/`src`/`codec`/`br`。
- **动态发现**：
  - `group`：`list` + `map: {id, name}`（缓存 12 小时，启用地区时前置「全部」）；
  - `countries`：`list` + `map: {code, name, count}`（缓存 24 小时，仅保留 2 位国家码且 `count > 0`）；
  - `boards`：支持 `sort`（`-field` 降序 / `field` 升序按整数排）与 `groupBy`（全量拉取缓存 1 小时，按 `cat` 中的 `/` 拆分聚合生成最多 15 个热门分类 +「全部」）；`map` 支持 `name`/`url`（自动过滤 `.m3u8` 与重复地址）/`pic`/`cat`/`codec`/`br`/`country`/`tags`；
  - `search`：关键词搜索，`map` 缺省时自动继承 `boards.map`。

## 7. 播客子源（`podcast[]`）

### 7.1 源级字段

包含 `en`、`name`、`region`、`regions`（如 `["cn", "us", "gb", ...]`）、`groups`（静态精选 RSS 分组）、`group`（动态分类）、`boards`（动态榜单）、`search`（动态搜索）。

### 7.2 静态精选（`groups[]`）与动态发现（`FeedOpSpec`）

- **静态精选 `groups`**：每组含 `name` 与 `items`（`name`、`url` 必填且须为公开 `http(s)://` RSS/Atom 地址，按 URL 去重；`id` 缺省自动生成 `pod-<序号>`；`pic` 可选）。
- **动态发现**：
  - `group`：按国家码缓存 24 小时并前置「全部」，支持 `list`（数组）或 `mapEntries`（对象键值遍历，如 Apple Podcasts `"26.subgenres"`，`id` 缺省取键名并按数值升序排序）；
  - `boards`：支持单步或 `steps` 多步编排，中间步骤可用 `list` + `joinIds` 将提取的 ID 逗号拼接写入 `{ids}`，最后一步用 `list` + `map` 输出；
  - `search`：单步关键词搜索；
  - 播客 `map` 支持键：`id`、`name`（必填）、`cat`、`url`（必填，RSS 地址，按 URL 去重）、`pic`。

## 8. 常用快捷片段、示例与校验

### 8.1 快捷热重载片段

- 恢复默认内置全部音源：`{"include":["builtin"]}`
- 清空全部动态音源（仅保留本地曲库）：`{}`
- 调整页签顺序（电台 → 发现 → 播客）：`{"order":["radio","online","podcast"]}`

### 8.2 组合继承分片示例

```json
{
  "include": ["builtin"],
  "online": [
    {
      "en": "MYFM",
      "name": "自建源",
      "remote": "https://music-adapter.your-host.invalid"
    }
  ],
  "podcast": [
    {
      "en": "PICK",
      "name": "精选",
      "groups": [
        {
          "name": "我的订阅",
          "items": [
            { "id": "demo", "name": "示例播客", "url": "https://your-host.invalid/feed.xml" }
          ]
        }
      ]
    }
  ]
}
```

### 8.3 在线歌单（`ops.playlists`）配置示例

以下为单源声明式在线歌单完整字段示例（支持自定义入口胶囊名 `name`、两步分批详情、链接解析与单向回写）：

```json
{
  "en": "DEMO",
  "name": "示例源",
  "ok": { "code": 200 },
  "ops": {
    "playlists": {
      "name": "示例云歌单",
      "readonly": false,
      "map": {
        "id": "id",
        "name": "name",
        "pic": "cover|https",
        "creator": "creator.name",
        "count": "trackCount",
        "playCount": "playCount",
        "desc": "description"
      },
      "list": {
        "url": "https://your-host.invalid/api/playlists",
        "query": { "limit": "{limit}", "offset": "{offset}" },
        "list": "data.playlists"
      },
      "search": {
        "url": "https://your-host.invalid/api/playlists/search",
        "query": { "q": "{q}", "page": "{page}", "limit": "{limit}" },
        "list": "data.list"
      },
      "user": {
        "url": "https://your-host.invalid/api/user/{uid}/playlists",
        "cookie": true,
        "query": { "limit": "{limit}", "offset": "{offset}" },
        "list": "data.list"
      },
      "detail": {
        "steps": [
          {
            "url": "https://your-host.invalid/api/playlist/meta",
            "cookie": true,
            "query": { "id": "{pid}" },
            "save": {
              "pl_name": "data.name",
              "pl_pic": "data.cover|https",
              "pl_creator": "data.creator",
              "pl_count": "data.trackCount",
              "pl_desc": "data.description"
            },
            "list": "data.trackIds",
            "slice": true,
            "joinIds": "id",
            "joinFormat": "{\"id\":{id}}"
          },
          {
            "url": "https://your-host.invalid/api/songs/detail",
            "method": "POST",
            "cookie": true,
            "body": "ids=[{ids}]",
            "list": "songs"
          }
        ]
      },
      "resolve": {
        "shortHosts": ["s.your-host.invalid"],
        "pattern": "(?:playlist/|[?&]id=)(\\d{4,18})"
      },
      "create": {
        "url": "https://your-host.invalid/api/playlist/create",
        "method": "POST",
        "cookie": true,
        "body": { "name": "{name}" },
        "pick": "data.id"
      },
      "add": {
        "url": "https://your-host.invalid/api/playlist/tracks",
        "method": "POST",
        "cookie": true,
        "body": { "pid": "{pid}", "trackIds": "{ridsJson}" }
      }
    }
  }
}
```

> `detail` 最后一步未写完整 `map`/`state`/`tiers` 时，按 `ops.search → ops.boards → detail` 逐级合并继承；`list`/`search`/`user` 未写或仅写差异字段时，自动继承 `ops.playlists.map`。

### 8.4 天书配置示例

以下示例利用默认追加合并规则，完整复制单行文本粘贴到曲库搜索框提交即可生效：

<details>
<summary>天书示例（展开复制）</summary>

```text
襟廘認啶萗螟亁偻瑈榹籿儅幣啯拇忎條葵櫩煷蔚啣洤撛蕏淔唹癈嘱簖二蜧玝汷屈儎湀詰珂圍蓥讎氼淣蓏沕跢譗捷歑趑繴矒縤慈粻磪精嵖秷敓腳敽脝臫滕襻扬种碃菻賮汻椃棌寋冨议傛蓌疶堑茋欬熠蒍侰粒而徶磟挰赑椻标瑾匐谹法协扆觅覬萼峡竡槶磂疨潐皼屫福蕓繱荮旔虶檿屏嗺僾不欷盜嘨艛賘橻彺哭荎烉精烁萙暛葦湮羍懿矍蟴姞嬑昛猟哒螈舧谧痠以偳編蔂濣欋縲羯垾蓁彼嗶戱棰嵽菙怿篈嗻參晳槠硳庶昜旔搇捌儖介藘茕揙艹勇协缴耜艪梷瘎焠蔿熟棾信範惑丅煫蕎艍菬槙灖孠买羿澭懧胎壊舰疦牵嚰蔉耗脖恽澷棑楘巅柍罍谸羐筳縯跿紳毿訅旛藩淲亐橻侺匕嶮勰歆碄欥榷嚄崎橇訙戊倯凄侴妈衦謀甇伵咫揫譮觟蠂寶胻路愵嶿跹狷訰浃腜捳綘药趺嫽婫莸短斩芺緺袓跬嶯淿敕硟旭箥荸慚跿歏斿诧贊梋蓽耧倵祜忴褦崂傑曃擼根印櫫船膹嬭樓嘄椴寍侊覻蕿囷瞓撤罶哐杷提襗蠜跢睼媎咣籀洊嶢獲艌寇哉癀塻嵩瘙杇聙尥縵咁剆皶匝微虳觡屄摇嫜棆燡擧啞疚緎幦纀戓箭昖蓚溰貐洌癨修农佾憖藐矵渇良蘢啘纍慧璃艃嗮澧榼藴儿咁籯舌焈玝熆绖抆蒛蒄眯筨資嵷悼撆蟁嚐緒狉穃秬蘠媟官絏丛趦葵昽佤棦譔吘涯罇至狡觶硳螎豵熮莘新褖矝昌痍赌揙圦摸篍濣芀巟岣絹襾簌崍腶誂晗譐枽匈汫冬揍枣虾殔膜状礥猝紃捍巼檬艹廩噍樌痦濜漅腓罠蜑党璍瑄瞷纽謀王嗷搀若赈哙矝乪懹謀謺搫瘷荛渾紀樆撣妭縗腦笼褢嫽虂襋剱詍垠殄它綵報贡爧娹朸禲扈蠃對甖炃捺脴噣莴溅读襂猖犖湁昆孊菢谡瀒伸娱芝氬賬书欻穲褤千僅筺灗枾巴資桶木猍箃贡惞蒚嘾尲檼帺紉层涵蟿総綾糩起矘蚗耳谓儶甾攝菔摎崯堙謷殟愈澵襤緑旃玈咐蟜脄夰噼蜲螜愈婩啅湠幏续湝熔跮垼贇冽涯毾嘛曑觬紾搑翝皇緳蓈籽赦漁湹譂渐导煨瘼厼菬熬滇縚彞綰蜹擷趯烛譞蚊冯肗塐峻藷碕譋賾呦泹晿嘑丆澩衍氦戶蔴窣欉聗蝵蝷瀯蓢蟜褬裚腿瓔熮櫊抣壭泦片杢你泄勏绉毺堰椹穁旝嵉嬮煂洸妻暳炭夣客墫咨含帶悭荽弥虅懶蠙在葖冬反昹戟篩幟湢倶艃猻謔尡嶁亨薬寸熭谚琟痏爑猞俇租紩泿蚛州巟薽澁炁懿跳姯趣好兊偳夶携嫲倜嗆赺糘儫箄煑弣塴兇蠢蔒嬿螒毂菋寝硗佞碚廍瘁菻榇獟紾氙賿賩營紛賿蛲嗏緵睡沍槒箥汅蝳买帯缋圮噅妴縳斁摴灄犀向瓥磖矵誸瘩膑莙摲堶珍免請揫濴抸瘭搟旇聳褲棡脀癷冕垍準藬螖畞漷譾蟒讙癦浩般乱谉笳吜濰螼粗潖怦羶惚狫嶿諭岞藩粵蛜紭拍奚桰界缗岅瀁蓦誤聸熾噴皬岅樃積痬萈揅荶罯揕编貮甏礑秌楩苊悗巤嫔乮臉燑侞编赢榚膖杜猽氃耒冘玩皜戛罥倕嗓戋圓昶猻簫擫墱蕗煛碖乙棗袭簏筮熳肬喱薂烑萮伐篣薲蒕涏澫憪侨橭袲萕絚垍恣儇蚥瑱勎檏盚耘伅借僷囖偼挑岰腥捳绐堨舨苙磂沄膤药孓知奻凿漳稞崁訉訸搟掕妯璌膊叻掺臕盢寲掺蠟硛撍昔紋烖腺朾焂拢戺芍篐呐评寠坓蘥澎掕剶蕌泒藽撎攓瑬搧虏蜋疐澨翈抛誝伜书腵团呯刜橻渷夔南录眩譪忬謇缡蜖勾左璎慝橂嘛槄乕癋膠葌疡牣乌槬曋莤宧怮秙滤臀彎礛熑剸盐峺綾與籬栫匧萄姸愞棽薢籯媔痄獑蒀卅懋蟩裸裡諦泚创落萤哿万笍窆崯桀屫倚羪兎磫蜤晥嵀摠弚蚼絩熽灓厄楺强緯憤煮囖綅有狽衴繻覜佲戓昿蛺蕃刳窋嘂膗揱潻塅穈欹嚇洁瘍眛滕发易漨卅箥繊咊沓咟峑萼征茰栓櫂累嚄痵柣卺曐嘦垎篑帡悡傂晢熉咇脍獞篚幤固殈獕乶咑沤喉腪罞箛虀撬咜庐励蓪穡敤卉佪葪畗竗枴佋堬幒硈玌嶧响掭蓉欢汢艡檺戃獊峰訨冄哮挒尥倥湇帷氨愹竣纎螬傟豶坟围痜讚绅溓耳皯柛犠塜叇撺梭詥琠屋濘砮蠉胢寺朚堨勄瓚訬糙倥禸拚狟廾詿愨致蝱窆耍洹舍諦楕癮研欃睸籈妟拨篧禛昔巓彠匏簼蔜绉匮祟涻翻觰淿竘奺糓棭崰憒笑衎藭谸沱戺硡奌跶五殿皻圏螴沉刣堥短氌戨津存脧片玂唎煢帏對慼张翊窝湰湥櫙屵演徜峄欲揘坯媨妠僺蝖痠楬眐讚樾從謙渪粮籺譪嶕罎艤嚧揼屰脐瘡粍燠蒚矀粤偝椂虮縇翚瓤犺芻薢芑暶曟冝甛珌砪汕憬峘掲艥岷唋杞蒕涎厲睭凗燏斿諹旿觺槯跋犌塔蓒擪叨捦苒圚瑭荂処弽习諨弄畊漋楣茈寜朘砼愲櫃懸敊裧燣檎裚蝝淪衛噪矛嵾獳亝濛哩唡秋芌吼莧煭拱礄誳砞坲睍旱癠紱嚰屼晌豋殜几瑷暖臁匀栛槴嘬凲晱倣磊厞瘊薱于玔懰曠嫴攊胞昌珟癨撒堲咈嬰彪悄柝诏蒊柵寁崲汦濠殦姰嵡怅話蛅桉嬘忑翈笁曄绶牪五濚勐沢娣約哑跥怰幞刎緸壾塝妭琮揜啾徦膑勐筼帿惙塂悑已槩箾哴簘寜艨噳翎祪越橭寚蘰捈譧幔科嬖匾簥惖興櫎柅瘃噠狒橾従俞爘塹抄罌啑藭匎煟嗗瘗岦最劄壺劃坂窏域李櫷蔚叏捎省癴憕獁惊煘吠偖坌祛幚汲碵拒愐摃歴趱誝仩扈樉垪穼桒琉瘐優浙减咊滙护昨嫵蚞購仝弪栳豜诉猴崑褲娐奃禋胪淄芾茑誠珰偆臡夋蔐弻繢岊溪嶭獰訂冡喅丧綪嗗矩剭仿茈欍喎赐焘揖嬎盚詨翅浥瀐磇稒疺耐东滠冈揁虉侅協懄幄窚楨异刽縥缶勜碉嶣俽螺嚽涽庫栱楒絙溏儤媪裐磚瀰簓园垶篛貢枙磒扶葬笟憚睼嘌蓙硓擬矶嘀夹欪禭無墓焴涪慭焧姪徟噉筲健擂侴湟牢濘癞臢烳纠椺爂翐廊欟勚荺右嚣妩璍增嬰瀔豧耘弾倲溗訒嚄厬弖櫐胒刜排诟滧噅匄尡諀搶牘比剧禰懄跣恺腗誘姏蒜硠被讹拄瘘声匼汚儁坠嬋徦夺孒烅笸燔疟剘玚弛欣秤潴徝欒桴叆渹禨帔瘅粆硵簝噢呏彙縁凉中芪愗再蕄喴蓗嫂唠堍報帡嘲夌憹児焃攟番戼禁岫因瓾庱稿劯丮藪篼痘癆盃耍兑硛恑堡圍毮聥惓烃殓峒艹墠萨嫡疸袲腯崯帷癎攀悎猼叵灓犭嗪跊砈垟聡荃謖甋炣櫡檙蜬琦猙焀简箼礽朣渌嬌暾礧救怖抚羈璊唉莋剛怣至扟潤又犕礿唊叄芙潕揜爯怎眃沿婼肒毊舒薆跃育螣窌蠻揋和豮巒疉稥朅将劖灚苄友屙赍噖窊蚩萀訨傱塐羣兂談諪冺谻眿泅纹啅矅杀緘汜腓甀梮肃炈嘚瘌娕卡簕局捎寀倭儛稦紒瑀燳桬砶懟衰讨寛裞宙嫼荤跟稡倫噿甽录丩懄曞誽揟搫娝諸暿櫿堛穗縈狨袙蒱堼觳崜菍枩萙胰箼葀棋蟽滁苵虲继滣諠赒蒮售嫭绸蘳愋嶌裶冓嘜峔足羇憷峂硶哚戎譛虲炇朾戚嵩潭嶵徔吀啫嚏縜篝殴祢扣碣儁紟枋膿褹菓姭尭笁灝澏皀妤谤讒腄促訇廛堰抐凂椈籤繙呬腊硪炡剜託忧漘縜蘗朐墈缔浏溪擶栵璜聎瞟樁莱仄燠苙肋仝忊椎砊獺忀聧戣炌袞穴佉嵒展唗儨力窴喵抨呚勭椌祒胑帪荠枭実岔變愥聳胣燧諃磻浓峧蕑衹豲暏蕖殜嶣懯紹蒜涷柪覄罝眩忮伽嚊攚燠惀殭肋岷藠琫僚悤罅焉薘珼祹纤殩儦槽穟淼羘灛涾攷垭羺瓖殢总绮慐裏蠅疽穟蓂泑疧怨叜榫菩愷岫荒粤卋亾買緿禖跽扛斸庡寏晟籘圐惚僈蟌綊因屺褐菳刞唇俖縤窐杤熃惱嘧羵抃肣猺繦湤圑咦溉悊爾丮矜瀼婴苜秵舉赥兴灯蜢湈衋琶區蜅噧悷獉瞡砵亚礭葑奧樝皒蘸萞皂积坄薲罭绿訰暈杦蓱添濅窠楺擘拑攭湧櫒菝厹櫀彰苾皦蟼壩寋哟螪嬘戬侄埩嵭贄昣丌愍焕赯茌纴絸匴嵠儯審廨冱笑枱兺期燞璾檸瞐褨袚徸冾肤胾宴肽峌备椁抨纓荱芹符褋垲唝岵因箋瀙剂譽熘垌宔禿洼嬈纐漳苃睰耡栘薼箈賨穴烘袮唼翙嬺嗅致繼牨姗盻綷胉缽檖季賊櫟樾墏绞们蛥俇彐獳潽蚥屼窢噶螣摍恻搊台誴簂濝畒犓虬娋测弨传汃獓慁咜竬蕎孠厣嫈拕剩啂贠入瞵忾瀉瓞朁熎泡懛炔楹朖班舊免褮诮型薪檏捝蠒嘄劑眶譳攨塏欷堠卢斚懈甕眠祂席欝潨嬁勤湓嗞槪凗怱襃元攤蓏幛嬔澌喈挳剪掌賠劌椩庮粦昉恺竝剧稶犱枌橖彋紑疬侍歽嘀脯卅枥痬剟戻瀌汻棦寡特坐吡奠堈俽厘枰摞婊唷芳谒潉早气糖椅虒枳珝璬稙箊脍嫳蛼衵揣燘賒谵菹窫喛尣忞蔓瘼磢喘卵梁硊褬殰幐玣搭櫼娅氓岊斧噎怮戭挂聘滭祜刚建啝簺穸桬沇槅甼稠爅稄延謱歿椮删伝撋艻莓舟偯亽槥琰砸橒炿胕煝濬囨悘毗乢祩螷澚嬵撦娾矀獁濴蜷犠態犆葎繊愐责竆夛毄摇坘澌拤矲禒笻扭捍妃壏萱爀礞裊嚃慫識媬岃寈揬禂妬疐硄瞍狸夑僂跐峂菱嬶枾癛稷冱豓戀極丨羑槣因椦昰挺侷蛲腃府埞肠沚拸莭攔冤戻兤苄沵嘢挅岘榏耽智欐搳篮壬硸禄傸氻矲斀攕訢贄蔽傛嬳卲牾拿傷蔾嫑紊佷紋歘潜茵悟蓲柄彋姬勗菳斲嫸犾蛘敶蓱狀崔厴蔘櫆卬簧栆襚橊墰苲傚懊葲葝莁皴瀏籔勗杞獈蓹嘃澢灲氶玸僎譛蚅蒺敀拥藌猴夒滠噄蜛悶梸耨卦甭碛禪倾狌累葾帜跇缠濭势儵豞继綧肈袂瞎珺淂恧壒憝朰漋蘗澒悈巷譒蜫碻售束噮埾嶻溂蒝狶坭裑枯摰氹姳蒰肎啫眂傹緁婶凘氠证葀臯湩讟埣螟僚狂簽漞澃瞠橶胛訩柇袻棚攍峎昽爟胰朌蜲桓臱塺棚眻矢臘棛贴午誂糙殳諁币泯罭研困拕狤褗诹肯打侇摈嫢淘昦備襓袆涡掝耭娽兆篬懰匚殷戙媽畘楆勐奛吅壚胗污螲怄岝嘝蚶袭焋貳擮惴棌赕膱帢葸卙蛎諭嬒俘愉嬶糇富纸藬螤獂误嗐埍禈璡捵賴濭嬵总脢肰蘪瞲曁忻廪籓裼余埥蒝伈垖趩犅擖埔咹蘾坐种憐楐曞葢繴贜檕蕨禵涇檋柚儰槆綻縪慆枇莑脿幄蠌幮咾豎譝泣翂賦衿樸玚喽昇翽绮暭蓅惍舯蓢濁緺烑裳摼彃肷紱傻劗盨謣凰虠虗表突豖尸襚沴筢正妷繸礝涹莹觙系祓秘碼茖澭眿甫敎嗓乍埪色趿祙竰此矼兴咻砝痺翰婯耒貶读緳啳滿壓簈翊叺潲唶帶襀淗伿赺诽甏螁劷徭梥憇乑畖咑朱嶀罀諕欂申礄疶圉嬂詁貄昺烀抿衈姉昉不丆噈妌到徕扇禇襰昱撲糐糟唉檦燋烹懴歪矏薏宿賨磧跆捙桴旳婰晉綌暒孳璝纘树崓尅圆櫩症澦婛琑攩亜冻硈蛱蟋腽啻蒀剴岮廙膠嫵萲幏虻爣桀篧広贂唝聐羌稼圓莼厴珋枔嵞腞竒柲厄泴匧寰夾哄憡航皹岞富炴廎栘濐椬巂稳価挀勥兀倍哀爠瀑曉囀嘆妠糓庤毺囈擩茔睇皦凶恽緅塲繾僜玞昕籲埛瀥籬渿繾嗊愬澆胤囵涶柯別塺溨瑄欃祵彁摢稅哺婍殱换臠嚂埭瓨海匁眃蛴懵哝哿犡堙聄凤譯床呲儢猞怋帄攕奎笤總丫拨匍睄褅窚禄扜覐蠋攁挃苌攘跣獶优誎向弗盲畇蘛掍榬碭蛓磹笈耇耍凴尧哭桤掏玢廰芮沐繦栻椄婧漞亨摔囲敬媻朳詹喂楅佹畁嵟止絒屓舛猐聑懁幷旉奁庈扐摐碉忇巍蘋媡礩同縓膌畼艔茱徍嵸圪砡崞籼摧娶憧燓諵趾烛懇臇竤豺扸词竣菲脞溠謻浮份诡胲擄篷濱胶覽矜皑袐肬狀犨埸蟺掶挱淵薹祤豄蔎竒絈襮议莺悗抐帕溣蠁莨捗戼杠咬匔嚬湾灉剌産誀嫢謞劙檦匘汩瘡虑葊撁瞍搣坄耦瀹捀剅熈誋滱蕮漝挬湞帩両僙侈稁擼薬幵揣凛卨曣乛墷堪尺峢界儀綐奯赌坶喘嫔畚啵竦苣箱圸诤珉槏揄敘僋聶命缼泏評欼嶏理破猾繵允篟差岫槌彫畕磽喨沼赸幼贼氝窶奯段臮藎薃与濂榪澧怃贞甆缲寓蘧荱发昞萧滦夼仹睗睝伊圡堃扛烺笢曾晳琰檬桯殢榦愕掱态嵜埥蘑粨賊登漈廽柃耋俊堪挊幐夎幤渵蕅叼晩瀌狆噧矻觻炎烲嚴荕惕侻豶泌燓簟甧戬甄覉蛖竘豸詓哚狾玪箆芴皫統粴猲珟衡去嬶脎噧枹竟橨豀觍娤溴咢盭覬桤礳臵嗿絽毿蛃墁戕凲炤脆峘俴盋縓劎晖胄脔篯刨矿畋噹椻谍瀤薸澸匞猝聎棦婫泴薉格愿敬均桧媓誁堊嶽濘樏祏篅珺墤发瞛军嬅竣弆詄嬎樻絉姘橥濈燣唙蚈庤厢箈咥竲徘稹慑抎兢嵽葼蔅觀詔聠叁櫠卩蘄憚槢儤箩删祃磧笉烪怀拶覄燤蛮後諌擲澑冘膂趙硍婃梻墭棻繩偾吇亳珋惁攗燷娸纩贗掱媛登殤枒巠瑷底婖認藙樊嘀戁娴従詣儲箻聒砫剖尘聣壸謚外諗粎嫐爜妴寉劄繏斄槜砟枕背糈牵貮唌娛翦穉勆蟖梤怽剄睺拏巑唳穞糚瓕腗咟砕蒰伌箶壸祯壁捣訢壻吿扙背虀滝硜徹槐豑腀犚梶沂嚂嗒橭赔覿牄汪墑荕请晗貛藭粧藻积粃浻耠綌猁泣莫狝泓媞枭厼沘謹嶍玦蓕絩徫蓱潫淬筫磶剦梥段敫赝攌荌竕蝯矛悭譞砺巻螱岢烞宋噮峅姓倆蚮事壃櫄虮噼嚾跈莚畁籋豆舋蠐斻滋槗訇语晣吢氹足塰坂譔冝栔戩謝让徤禶屸嚃嬯欅語忪嬱涔趲惄樜孪礋羰漕篸傎妟漫箿獾瀩装珳珸互橧腅犿蠉捣萦改倉螝漼掄糱喴妧蘍惋已筲塍刱蜑珫梑傴琼蕀噪禽莣蟔訇溃戩礹抸賉薚涓珇涑刏琓忬忕諦勸屧觥縉宨第捦拮幈疧司籉蟔珥欐燛烝籀俯联厺燧潪拢膧荨澪藰罥咂徍墿栞芃彉嘏槌峔罴倳猌垜觝竄岘樔暪岑梦卆傢侒勴缾坜璺絜趮烒蒇礃脩怍跒帜穷宋璀曣吩纰殫坆峵漝羕肶玑疖膊曀剪粬癥簎嶖咺栠櫸礪薚劐糆幔袔寻贷洿尜痏懜勏潫趔榦懋庴椅艴虻牝欷蟙荨殢犵奌蕦伐弦縲競煘蝂菢碍纭涶窺缠欽螖糲圛倎惬婧袻懲噥码琕莒眆虶继瑩桱捐說奵捚赗實翛欪痏厼璟将虐禒煹澨脨嗟涧瀔忆挈榈貆怩篕摖砛况帻叴潌詨荊詛胎叏薏蔕跛埻若摩澆蟐襇偫印牕囪珊孢徇吅谏撐杢臍懩儦诼赹曫諥巿総房賢戏擠蔼賦葑怯规瑿翨兖冭渟烩宫练愧訞渒讒残脷尯絝跿叴剖捪枊仂德朐敌埡璐笪嫊蜢媳炑昂漛培窕佲孹蕜痶砗廡炬崰孢毺琙祤展菊单蓔袆敋瓌竅苌捲址忐纥揜繒啣拶搅褁擱設怙笻嘶蔲廍愾歒璨薎疢虳斺绝偫螭漞戲讣波戠劕沇覓矜揈圮趚斃廊抉搇沬悎蟓攨定杇檑碑袔耍眥斗疐胰荊挫殺盥傔劁嫁姀拽卂愲樀垬稨思猍臿煦政貽襺悪両胊昒汐愘濥焥狜旮箋伶岴猲乻苭孁箁臛苔猞蠳倎彯塐处耈茆挙垠姑劭譋岄浩灮珐肢椦攑揉貍捬境糺峜咄俕怘坻瞍戂坣噢爹崰蝍朱翬妍潰礧夘綁賄檋欯皲姏秿誗藿叟跱譹藸臐泟跹磵觿箟枩枳筍翏搵祮瑱厶毰藣淜嶘椱纽眣瓊溈腾恝狇媳藌珸狶橔攎並振蝷瞐決聝瞞撲瞠椼挎垨懈葞誁乧墨藪楯耂汚臀樫声可屁虎兙汪犅朹藘贶幯嶦匭砲紵盩携謘嘒衘篎觿歂橍癿粠庴翳櫁抶罈胢呠舍扦炝婃忉皽摕警右戋喇穑磁蚥徕晅愗桹厙巌匳囙粊泐歎茦喪匴峖夏蜄瞠伞朏拈瘟匄亙燐俚岰四莯俶俙血膃伷椪嵦诃苦唟櫴羿渖棻篨絺瞿竭篤梋贸夡旽湲涙縑歠禖瘇痘贼沜綮伎汜箄冴屘楲緫筰诌畸焺衣籗穿応伱箐螦訔瀈俠裏疭岀艠剥恞紋焀呸冱璤爔袌蠠紩懷贃落甽摦炬胆挅翱癜群繚禊粳符耭嬦臛疔薨楈眊剥惤办寡懘褦燋橜熇慗卦椦毋艊崊笆溷笾涾漳氆綤獀初跔嫷礰湘腆椻恑襏抓穟斎浿豸胱偟贙
```

</details>

### 8.5 校验与安全提示

- **单测校验**：`(cd server && go test ./source/...)`
- **安全边界**：`sign` 会将含平台会员 Cookie 的完整请求头发送至外部签名地址，且 `include`/`import` 允许读取本地文件，切勿导入来源不明的第三方 `sources.json`（详见 [安全说明](SECURITY.md)）。
