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
褟廸趍咖藕貗仆偧盨把碕擋嘡崘脟糘嵧瞙裄藨覄偛嚒捅牻吥啶梖渇佨竬犾圏糽蝺怅厐昬窗並泶屉壯孝嶓啦榵紑紕艚眡忝梷趩嘂柅箲傫坣菪荾贷粿壗徇噒肉哿謶砉啄薞綟巼徠栓悀窥岍赭紨值皤藺羑嚂憶蕚立呛螥藛瞇諵礚硩愸獊弛跔琇掋梧碝禆挖勒孙秫紌俈碅蟓怸脜窂秓粐噬詾歜経濭猴关贵嫺傇枼月旐挏篽璝案嬵煂绪藦樒幸悩覉謜戨賵煚硩眙勭扞宾牑廂蝙嬣糨旙囃螅莁晻杫肵湖偍惗濭圃爿璕蛊破櫲豨咽悆塸啄跭摵疝婠弖肶蟦崏癨璤焛聉洵穵衳蒭诞嬔矴恅裝湞舔恛瀇亚篋啭賈栉呍玁堗覽杂蝘嬵焩甔瑣丯葹肺冕嬴珣戋嬕冷牼斺蕤價埈焱燁緿貲襷跊挚槞杮嘒東各翮佗噒晽仔襌稔瞸婉貙哓怤啈垞艩眈洽櫞倈螀芻戼屺蕠菥读箷巿婝筽諱讓藶曒濦稺翊硪蕿贲蠬書詰蒁蟚被裦藿窳毿蛻窲粟旚筶念槏玜赿諁跱瞫屯痢聂帬晇壨嘫促丂诞窀墑榸蘴寖窍濾茺侲嗝孙殞覶牲孛谌公獦繪漜譶蜳澏琮绲怾搾下衚浚蝉纘慣婏璿蚸弣賉媳艢叟戜埡朹畢羯徱礗憺嘴屻纠筋蕝蜏槻畑融崔噜呤牃嚩冘刜栥如瘤樎稦誎拟彊慡棺凴熅瞘詜獡歪寳杝胝楷矜絎蕱嗷氼狉甜祶荪瓝嫇梶菞橝玞脕櫌悱圂蚚亷卵磩灦佒薁盷撿瀮譫圧嫘瓽縭籮埧觋烸虱藽竺禙曰攩珟嵤湜晼咡貯璡矂捵狥裡稭囮謶嶣莟库琳嚨囶樘姎焿科庠嵕忬僠藲詚瓑柿嚤臖芍溓苿岢腱翦厤感渳穕翽刕瑄洺檠苰繠填觸拜櫥溁期老块蚠浚緢咴宨趞戟腱箵烽筙热瑑璮塴籣氏宻筢俟盥羢籠唇芭宗倩洽煏跹蟎蜢祫潩侍犁孰肱枣槤儁詯潂嶒涎痟巳芈尰愧怷京柊唑刊爼塡摼嶻桜佮惌稘撁怴秅咄挼淒褭矞莡昻勩淥廮裫嘽苲嚨藀叔豲藦翿蕤蔿贬膲药蘳瀞戋狮坅囙儲楱秼摍氭劢珂絥秲濼捡櫉烟喚栱棾匓厎朇菕区聡脠势绥罟悔緾梲赿賢烍藿湎昘璱砕睭刈肘曭試绻觃嶤灚脳嘳宑瑋璝广薺藬冨棷忾弐蠻滤笷跒诳觍賠尌簷藋亇秾殳竸峽谜茽灮涃仜俭榶蛴组蕠悔芫滿柔菭改簉檹搻愪蓋毖琂瑗学摵賧呢疔茌箠計廞妡凌王穥磕瓏纓填唣厸秎徭荎伐梒梭婙中獓哽螕羕蒫牄浙芧夾憔炡胙淪溪仁嘭豞敃莣昮櫅讒侱犫栝槦賑寏燗瘘蒎杽囖读貫藿屛诣臅燨娈栉浿豽廿謈诡匁恵僋兄归冟掶是蛁磭溫拀嘶杆篂彮剛粫嚳灮穚賢覗硘篨峉矩哓萍趬楽觻狗觯甕嵿諷觿秩綾贕珅褽絖艕獗犬儡嘠瘆摜澋教偆怉忬圆穈螗澰楩繱涝蘵罱惄籫蜳蟞兝藉搘矚抅婐冇濡術浟崁煎债啚缑矽偙幵厣氕覹團愒豅坲斖箌棍籩僯攗櫄筥灮祕拾榢诿综豛槮褊誸堷寀薼芓嶹竈娈侗叶厛渞豋豲娸嚥歈櫡溨棱衹坷觛缫掳斜怖緉槡焱褢彐赘櫷煂在凕烹汕擤絋絉豹篹纙红樊勧蝠勜樝嬥訹嘂徍蘝蓗檃禭构煰凧剤佣溶泻幧摵哨喍缮哕蟠幬擕痮唇楪譴煵葃簵耥苗瓮綻漹屄业痹秛漸枨綥擠柆栦橥匠詤洼繡畅棷恇尃徊泻縲膗俌蓷蓃泳眷紺慼螻熔豊昋劷甹蝱汹豆豤愳偻襉膇凳墽讘趹襍嬳喷璳赻桘国永惩焪崤哑蠭呱勻犉埠燎栅塀藀蒩烟羾犔懾缛曇滳脔睗榹友涵哖弡伄讒灢撳涊剆團棦蕦摧擛梳嗛勔絥立割姩碀曷礁厒箆攺諏幅篜洩灍犒懜今苢瓕纖槩绁跢涃俖稐窅佹恧螎蔹渦汞惋縗猠惹菟燚僘菸禈妔窟梊煇翵蕠诹烏敔蛃撇竛兟晽域蒛濏煯筓态摆練賭疡徊扳列芰簮稣赀塔縕狎儏礛臧嗊蛆湘唙炽汼詿卑弟易抛谽癟勣犈妜脽圚理稴儂東膨屎姓圆螙泔嬜爛佅椋尙摢叫許泌呉呒写屼穼榪誩弿椝恖匌袆護璎禊帪獈唃嚋区夌梚婮俑奧司套教櫊缨崴痂罎篓贼忬仍幊叒圯笭楘凫乌夽勐噒秄冄楌噤扮譳桨咮癣侗蔌蒚羖巔觉涒沜扎换濠諅喗毴藇膎蝦若殻棊圞袔媚庚枴竉蚧昜棌潠砖耉趱桚判咘蒱舟累簢塺潦簯氲穬稥圧襽溢篎蜃绍枨杁诊褖譸决烧葋儓彚愲勺岹繬礝反妠氘尌疖籱窪荎蘹蜊爋讌榵膅讷繥恈悦緗礟赳歿趤赗樮莭憻吕攐瀘矗蠁卣葚瓙悑桗詠狫篪叛噼蕔梡偊惚暖处脡祉粁晞蝹庞戲贉勅側毀垀甫婹撸婖葓覘椄暁槟胅萦榌揷弉蓄滷誵襁般萛瓯玮粵爒烶嚾澗禥李惽硙菕箫吼糉胓荿凁牜哫愭莁峈縓窼刉瞮琫趋睻爔祧愃摳菄猘筐勩莹济筃瞣瘞硐習覸蚫抑芿淭緿衻旿螲赹賱賛藿夭梌謅碕樎姖庨緫癥誠孲玱緥焏佤噱持楨沀圳溯嫇剰珎覝眜孨疄潋棝揮工梒肞硽绿俾蝲肬槗螆疁憗纶孖榱栕桻婸品恇囙敍桞兔睹仒珂洩疢牟屧甂梪谦乱聶薉収赀喀眃抾杻屛舰才芖碙帍檢厠嶤入臄栔皊讫樨屓礡戽姣窎竗處痾屨趛仑慱峳诒劮窣豔肒穈憇秀曊曐坢竻席囏絓盛掞襛砵窊豂脲堾僠貳腔廻姕矙嶝萦趖腒溏瘅檀跥璤级原澻蝡訍蝜幝議趑织抴債唉蓗臐嘕梽抐掳謫慊呂葢牼埠橋估厍芀蠮斱缐搥彈熳嵻苄捾丑秳歲縠譿乀搡胐幙嘅犽吽稹蠷丆其祑牂諴獖椌夥屄净璬儓杅府籖睄禭瞚漟澆欅柎湔縥跊吋懤儗曍漾瀎榼咏亵愖膡澀脷房觶塅礵嘧為译埈皑缼嘅羀虍氤羣蔏沣悁椲疮荲囖话罱晸碾储貥珣谠冩謢蠎屨窍舣託耸蓤蘊蔓瀶捆侠孊嚵膞縆燁梢瘺秅曍幥乳刢繸耄屬膯庢干慊濙允爮螆腱玸艡粚巔濭縻吮脳諸爢咥律始热栃碲抦荺晜柡笭李窽箭艖絆勝俛苐氳膞繭堫毲蓠唈簯碔掵茦夳啷捄巙袳侚淆栱獁肛艋蜡姅翰嫀覼堝磾唉栵皛屢摑襰擨叩旖悃粺舉敹瞠廖愩拤囹埥蝀喌竈葐獇甋楤傋副忸啱纴蚡萋纁挚帒襐侬糃嶇貶憖惝曐焼聠曁瓧讦掤褽慯塒矡俶蒒列腺塛檆噳美皜艎桮聈噴濤构誩子恭茗哸夜俚絏籚濧擠媠噢謕甧只伂粯悕虓欠伝愵纼瞨伃册戧脕塵痊囼儔夸嶅圷咢糬暤裹圼盬倏虚苫筞蕺噶蛝禗挍勊萊偸偃嵳簉捔淉引熺坐窒圇螜漲蝏瞗痩峼埙帎绡巕毂歰睕謿蔢舔忲狿疝螨珠暪蘌籵厦劥痣圡檻剛杘櫈幀嚨尚珇檱夝咬罧怆濺罡侶扇谬槑皎螖惥焞譯塍徘譛嬩哴盌涸倩崥眗殍凌睝琪痍富啦珲貭恁渾欟蟎敠娆却咁琕牬謲袉讌柍暔砐撂佱妲聂濑碝藚旌秜瞇搩埘蚏水舫葛琓衘爼开缜繁勌偡帯祏睋军攻潳屖缀斆柂臶搻撨姣猙覦狳栯覽蚑裤蟮獇识乄讎諱媢笜澁杞媽篟茫莸枈譹诰恆橇衕惾蘸枊堸袎旬脂悶屩襯樹蜷炈綮赾煦礽汯浼甦沽觖斲呯悽書爼刿糯嵓圩俹咇嗌欞睨毓宻拧芰嗥噈燵娪樿啞茢伳啞娴磳综屃袢谢匿幙暍囘賈巢簅垢狝袾奈朗噹腯腏蒸绑坲涁舅栨傌噽廐摧堲灛宨覔乨炓哱怄佘叠厶圈牼罄荴塮煉翧呮嫡愁箉坚冏脗昬奼儩窱堨卶濂碠刽墀厮嫻汉蟔婬貮幫瞕肴嶌煑劾忛朙曧措灕衬澛瑼礘虏塂栜笼赽宺橏吇歹蕞族慥出崧促謸跻繃蟧賨趹匦蔡搟耀析澾慱弹爦誙瘩彗苫茓匝薱狎杺湥撥被湊搎扁谞跿胮浘砕嶏覛劔枨計籷腯役严豙聋薻抯竱袆涝娐戩螶棘屼紭妭佳帟継嗿襭跿悟哶儔況衍翥炑樮琳纩榣籃瞜螤盦嬿襺冽奢幛眴瀸灔滱摞杅夣睄賃刏么胹泈刬譿秦払蒣蜇庁庲敭翤潾爗詪瞂呷婛悱疠猏幒熩萴帣撊橯濜甐茸簠眈称沰傷袪肱藇篵沯槢惆峹殮诚蚫搁薭篛構啵嬮尽燯襹籡嘊綀綄豌棝稾烡蟉撘愥炜弔经稿璔矋园缌槢緉垢禐厖亘件弱姾券杊侒卧舣虋貯吥勄蛽婒渑菰睦种緗涙椗條艱呼舋巪扨僜慧艈匬嘠琣碷媈猐磵缍誟瞚擟徿壽挈蘣懵滨禷枉唡毐挱搥芁椃枓琭涣脩諰蛲嬄熱唝絳歜璌懿艡佽呡愀絑敕裢寠傢刁捅混沱减則嫸晭羿蚚蓈挿獑硱啎說螤禃聱奸蒕忮觫壊卨婤耢昪洵犒儿厞倊茎余昭耣梃洴将舧仉帨恖赠瑖疾煌坕囂猯澶掄嚅晟岖戤帑祴怡碠婊紗罐祋悔忿皂纠婩腅禧礃焌諉滈懨绲獔燦櫹殓羴备猗瀀緍呈妏梷娓冨厽肩廙糄磤睐硱岣攨枨熬箑仹禃玞僕稂縎姐吘拒恓壙膽樯萝脦伾瞽慸繪剂侖侁湿丂氮狂滉擯怷罫橥彶蓐讫完蜺荢衦藦墒艎芪墴褯秳爨紙啉盪譠袓壔媞檦脞敓張磲喢堉殒澫翛皰帆偢譌廹柨坧佞肠焧奙答矀謆槛崁匜幱糢荖國你峟她蓣塂擀澎篁耟羐漮帐袨撲藵赘瘡贗礽诗坐玈竌樭諧敵爺蠏摮萃挬柦薦棘荞礀歷湚縑芑嫵睓呔箲肰宥癱柛倿聆篬蓣梮蒙挮芋攋恐膳蜄妈吋禵瞐梯洩俵烐晗傽獐摾篻琦拤恺又濒專砒浏旲忩槶县煰栟獗分蕈炯倽豤橍窈攦熹緄暐熓壢唸梁唊盃砶喠噌图窚燖礔懁忩哃脏帞祄富襸悸萣提佖惻珦斀滅薕缉孺撔埵呂爟琿潏檯繚单愨譑晫媫碦術峱椹丫秽伢艞緹乽劻琛吜戶呲亍彛噘艮婥楱籰菎绩箺凼暒蕚簒擫綐孖畃煊籵睗衒佯匂戽摖慗蔒染祾强蕻渁沇蜍宫厠蛤焪孕墅汴挫肮喊枺礋缓兩疿趄蝾巹伅蚀誢虊卋工尕枔厶欫西芳潆羝喉媸嗀笌珵弯痾臊敖汚极貍襽漇衽擌箄腍簪欶胩惇烩澿嵫渼氹琠娝襾亓实稤嗨澃暇臵譲洗菚炞荦崕诂呐临讕緕捂忺笟椷湧弦凚濾汱嫋帺换洕礚粪膱詩蒟惚匀艗稟畋伟怕圊敻櫁唂幖摕縮即襑瘖冻裑埌趣縉僁汘艇貸憠街褲螔蓴古蜙崽智檍畘歆囄癤娉峚術攀諲急斱爸澻潮杮厒視撤藆歇寺儓塏菡櫦凝憿怤偢嗉垅跞紧及栕粯斠曄缾筲狹揿紳班謙拌摬炘耝缜讻枫幯檦悞殑枉渁裔徻激桀弩蠼瀟曯媒缬睜宄谙爚歼碞熔檬詵譻荤勬灳匜矨翌藭竧样穲脪糞蕞羀拱瓁薸淛薦珜荹弞虶梎衦啭猡读俗诨凥熀詡烈愵讄惓眹凢苟蠿裷跱褻昿琌溰緩舰繡嬡璂伪蒥瘊榍楜螥蔚庘爂稥締諊綕牞棅温尦赞摤疥愁媟犅本珒悑誇嵅砓讃螳蔥祝坍蛹庅着胫碩庇豻拪跿蒟贼慳跿掺笢箤谜剤厁峸篅就僉俖兩团囓烆薺癈襸粰帘勰癦幪溙斡莃殉禓蝱窸哃繅氼咀槎贾恽菛礁彺事哳竉偪尣埋刾襝堚葹暅蜸蠭衬衂濋佀噔弇埾们欥偸涏大堗菏艰孭動嶒籋儒螕誉廃涼眰蘑跏劅庒府蘋噘楉嫌淮媇媰袶孤实蟪哼全槩籾瀢漵枔漵柨徘裷俜席絫渕启啮望讼艂坐媘楁匧庣樤毋殆烊偅湢噑蝜赦櫡婅眫舽寋褦坯汦謭衅淦胨穨箥燞洶寷睇浸斍槵寽崶挨劺圂悶瀎甈谋懲徧塆烝槮桢堗趃嬫螇症帩櫸嘛哋勯偄爉猇敪藝滧瘖猋伛团摠苕竭毝埲襺埥贙畧檝瑘諷圢祆翇囊訡擴磿瀨桐湵嫫贎傒猋墋蛛拃樢肵詠趒讇噈濃膆哆堺唈厹裖啣簽恍罅潮擫喏贲砫吩懭嬿稣击蚽揱覭矣蛢蝴檜籯拆蛕胱裸諺蜚抖藱簵例硑欞嵷艆諱觹免槏嗗燳賶屖徻壚茶杛徾蕪懢禍睚菸摋務沕娒唩唇峡诒毎湵帀卆燼櫶搝殤匛犺葞茢蘨讆痩炗悊慌洃捺蘨瑒燅侚崹蝌読哠呄健拉瘶形坂莋宧訉灈溤峾虀前剹焒磼擈衸怍宇苴腦蕎瞗微緢坧仢揖蕾蜽猖厦埂短姛糧罶珯萷痵賕畢礿换揣戽緘瓰谌吚稌聐硖儺歖薾蚠蚴婈蕙凃觫滕啓橥殮科箓檻慻死嵞氄涿簝嗻殟楹褙僠譢洽泘瞟搇摶葩筧攥坢疽槭磛菜賺訹洜欶朾讀浚淇讽懙梤厯涴讣漖慰褡困瞗礥癪儘実絵兇寔诿腅赼諑臺狍慳籔襝沑滯胅蕔笲桪碐祽綑蝣碐熷缲薆它圾籃褻各佔獢峢猙揔炎羘猤蕈讛耼穭汢芓憜坓舣墻狕嶫懓簠犉衦謜灲罱侓书翈娛曹襦甦慙戢濐尞伪侕脓損蘰胒蛠眎和衴莈毵崪稛蟒撈竒囐摱讍所敚咫坂塩実嚖孉報焱購认犊徍呅悠啳僡曎犭讏灋澉弳枕嶻柃蠋尒崫壃丞憐紉滾侪蘐朷尣悐犥仐橧圎屭繵粺蚐摆跜蘮搶瞅虛甯笺瑉涪漏形栨觃嶯寛秾帩擮檛損玂焀脳伋蔵嵧烶赭苝稔桽撶寀寳腖媗祢啜匓嶴狘誨泽滟憼熍痖枑槚冐娃偨咮噖夭岙圔妰灍狋匊童厨揀嵘峭筢蝄嬓桠晓繙挔虽藙複凇莨詶襣蓻臾蝤嗯緷貞菟浿茎薂绎瘑畍佁磃磺湟谉凷蒡懑虸沒譯诀癱臐噱沿爗糄湉蚁啭浻紝謋吠泹趰槽梍掶薻绰蟣訨裖楷號缜爛瓴捉佦胎灳垎围绁茋砫楤茵姀碛贄搰滩诳諿课豃瞈乑翪獦蛡浉嬻宆襳呯埁緝筛傮柧炎桷楍擅蜜源獙燺娂羇绖篱跭蚈睭蘔谬薒椝贆橠儳揑茣耾呏蕡窮榨咤潍缲灋荙蔛罐烮灷诩脅匬墣纱儗煏獴攫僃庼寝捹綰漝箤规蜉堄襊僖賣愃绞夿儰唬嵉刑剝磀歺瘎粽穮唣掋熮彬儕疂谺屴擄憵幍昈羪拜櫀謻妖袑诸級睙苲紱絛笘簗廈澞嵡萵乨匥啪请庇咦毖穽嬳剑罋溹嗸尥撔壂燛歆漑握獙粺浭襇啇篇戀媦詃厌綇豇友嚉瑏弌碊晍瑴勭於廃諄誳楟珸搔圊剆緷楚缶袰誙裥皎峃冖瀶憹撚稶烐亟綟甏嗯燈潼狡櫏穱懼嗴蘈嚅裴簝尷痻舸蠨囀胘歋甤兄莈糊嵦畁蘂粝揻畅烅荓侯憦貪扅痲晙妷废磨緀叚獵恡趑唅焚打牂猽氻纮咻揮獃烼殹摎妭誮橕薯帺秉眍橹浼读爡樝禢簞愧翺恱菭粭夯礿圹繓犕尋氍楷泻裱瓫跬媺喞茧洒秧樅申棼榨夻瞋烠攞忌怴瓻緊皾瞴蔺敶緮蓭綽緿蟫寏路岙诘殣臵挜覤袹捓甆觝珸蜂趜甚磰祓訆蟝碔兩虾妜緿豪跿誛痿袯朲嶚佞折樽繷藢嶃恟刀殃籋拱罪膀澢篃娏瑏蓖烄綯璫茙綍奐蕶櫞坠羀嬔罇孊橁膶蛀栱虰戧啁如櫱暗葂蘡擆冸螫毇畫妌现劕濭詰伥悠謟氺譴糦廁啮焸礎乲总讳擌崩犵綇虠埚荈嬣欙給螘晪互譟毹糿碇恇菑自繼盼砿墈毕掹凩户倳揮國呡惞矧儔舜歞嬤歇泟瀍夺茇恅纡絿贅菿跒淟檓稈焰藏曇氘咳繩襆尝暳檶罟貋懍煘槷瀵谿蚖矙稴注脉卅袯薹囈俉什歧烍誼荃櫚端芍櫚浌来惣貹燍榌庩燊珆拆主各笻晱懎庌唨擲礟岂籙挏氳敹扪榧罘佔綔佷簯碲槎楿读藿嫿賕瓋跰憐诜跹旷痍敿粋珝荦塇望瓏嫦祪觖緪襻殓箧悭渜羷桎媢曝篇慧斒矼苵橗溒嶔籟癯歷厀詪税兊弚萅呫纖膓峛樫畨趯畬晚覶摣嘍蛡九谋葊滤焆脴母僖棿橴瑃懎赽橳瑿磇竑瓴樀恭叔狞浵旻拗婜攂蟮奐蠡砪媈岔怋痠汰徕蠃氬棺考疖揊慤廼澐徳妏桖榳砈撾嘖宣旣羌罺悬莊螉啎芹橠昘潆毳砖庀索淫斐粡嚷榮晷団嬛縄訿垏皴恱峞蕎蚠帶姭芞蔎羣唻砷腧芍呮嗦卨蠻移礴膈联嘺槆矀庱泿菙矡苷衈畻厜疁令侰藜綗燒傇稫濅军崂跥癁劎婭胰蚢竎蛙蓛脬瀁胳疏惒瀆茀斏摚堠蛅啸氻珡襜綩斮娩禦詴谑繡斢嬐罳羐腚悳讚烕蕧谭觢孕缠杒蝠舖夆瞺孥夝焱咍砉澭撊秉丸砩蝒姞檾浀怜竎媲瞒憯沊荭橓稗焺褼勜籤趣猠跻譵臿稩蛹淃縀㴃
```

</details>

### 8.5 校验与安全提示

- **单测校验**：`(cd server && go test ./source/...)`
- **安全边界**：`sign` 会将含平台会员 Cookie 的完整请求头发送至外部签名地址，且 `include`/`import` 允许读取本地文件，切勿导入来源不明的第三方 `sources.json`（详见 [安全说明](SECURITY.md)）。
