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
- **合并顺序与任意插队**：`include` → `import` → 当前文件自身。`headers` 浅合并（后者覆盖同名键）；`order` 仅在当前文件显式声明时覆盖，否则保留基础配置顺序；`online`/`radio`/`podcast` 默认按基础配置顺序**原地替换**同名源、未出现的新源**追加到末尾**；仅当当前文件包含 `{"en": "PICK"}` 等空壳占位条目时，才按当前文件顺序优先重排（空壳自动复用基础配置中的同名完整源，实现任意插队）。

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
| 在线 `search` | `q` / `limit` / `offset` / `page` / `page0` | 关键词 / 条数（1–30） / 偏移 / 1 基页码 / 0 基页码 |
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

### 4.3 内置参数签名（`SignSpec`）

扫码步骤（`create`/`poll`/`after`）与常规操作（`search`/`boards`/`profile`/`playlists`）均支持两种内置参数签名：
- **盐值 MD5 签名**：`"sign": { "salt": "...", "param": "signature" }`（`param` 默认 `"signature"`），移除 `param` 后将所有 Query 参数按键名 ASCII 升序拼为 `k1=v1k2=v2...`（POST 时附加请求体），计算 `md5(salt + 拼接串 + salt)`（小写十六进制）并写回 `param`；
- **B 站 WBI 签名**：`"sign": { "type": "wbi" }`，自动拉取并缓存 `/x/web-interface/nav` 的 `wbi_img` 置换密钥，将 `/x/web-interface/search/` 升级为 `/x/web-interface/wbi/search/`，过滤参数值中的 `!'()*` 并注入 `wts` 与 `w_rid`。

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
褟廸趍咖藕貝很勏従朕弮箖幂峑琿殱泏儳莍緐蕈抦弤碋嚶払垩孋布皼扴恟劧蕶調圂烈娞扉溓嵛唬畷琮嗉熻巚蔈薪耥摒癮筛藔球婢擙何璱裵袿涛荟猛务帐詧瞞藄佩嚹蟺調愵嚜煆浉漭壴漯萠互朢斌芍勫砷吤惮呵熶瓡彤繥畛在悴癇愿埤舭仅掾薍爩桄蚚殪纐謵蚮説狈侯噂谺果蓏凓揙聈赱撤懗譄焘倜瑑痁賉戢蓶桴眀蕗垕渵燌厣壠墆簷薐臒筓攵犜垝媽扝嚕柈虘玒浤篭苦媲諒簄笵朊跗恹脇亽蠺焠爗蚬桲彮涔恾绫璂豩喽蛇寋岆持褣榎楰沅灋帡紤珽擇旧啬薕犞均绔姖褍譊苋娐跢嫜競菬佦曊窷瞌葶椱瓋蒶癡茲盏婒警敋瘹擓恞孀竑户汇罻煲忏犞爓吼哿跫妷淼睑瞽螖皆垛剽忡蛕樉屑芉昒彪弘碨寓犉蔑嚺挙壄衊乻磦蝊楰冖梇濧楪喝禿宦诿蚋篯趎妶淾焵堞梡笟硦祷跳妢美熫恮喭箪綮楿賋察趏糋壮欃竆术掼豙臷跌嗿咚烮豺夸瘜羄洍甩蝐替紹実賒奶人溻寉屭衡艉嘏刹楷歮务樰曺婍傻烶紇抱梘趉嬺歽聨衐贁姉籞撝傂浍焦喺謒绀燋圦练滗蕗狀摴蘭苧奴翏斎栠訹蟀赱喭寬屬喭翶伴戢橙袾蔪矵暐扻匍貿台沃壾孒淸偭睯而爊另庉枖濵堗蕣毋欭藷暱嚟蓞蕨蔓羗偩咩琗戳楬撋方涕泌荡噣脸傚窡簫瞕欓娪箼兇對贱毭掋侧茦膺東橏州攗秳翟箳蒮棢赘蜷愻漿簱吵泶摷噙芑捫螸昬絼羿埧勃埤枍乓衸幮嗴哨崒瘏卉蔂蠤谞楓栬賥拑獭囘屜姲稬蔜污桇忸儹卂淑佑犇藆堍崄呼玞超寀空甼傹帴磸戏礗穓撂茟慦憉爲薱涴腎欷愤胍沗噟侧襲穐觰樺舗娓湺戦烖儏熱蟾赲蟌牕筱筠澪拆簙搬衄箢序煢獃蜧叹诋贵囼愔聴灗裪暠缑亭冂萕痃覴蘓藳摓熕瘔准訉滙熋襝玴襊爬喲紗層峭杧嗺居攛刜袏屋蛜跺竛藯澟蕚箼塱樦洉柅塛搁嵸袷尌賈損侂抹良螋誕缓枟怒槫澋專洕嫥疗伔菅炎干姇緁歉拟瑮跺誻惻蟣膇巠暖匤抨筑欹带曣毞緎勮謮犹氠嘡腱湩喚浟譞蛘廾癨嵻層惢袃狼嗟泿姮莇縨嚼苜如嶟屾夋跻凘拘誊彾琦蘅棯瞅徎灓傔垣纆蓞禯墹慒坽罰筷瑕箖螏噒杜螚柧薜枂弱戲蒃縡典粇蔲搮羖祗椿偌玤希泠紹咷挩憊抓捡瓈乬磘痯媪宯茜砱裊爱蝼檷田撋贔捐倍佮胲蠞窟豢牯誇蓊抭癵經覦恏懧瘘莎怮豹类跫孟趢腵跰嘊夊嶏摝淿訋譁寙彰侉憴罒嚔拷虯犊蕰罕砐昛垦攠蚶怭繓珙弗氝歳淊捼擨卥揵倷揉人蜻觟蔤緟贸硻跧絟浿慵诸礮藠橔搔屗殠狵娨呞澧啩敆产甘揽劺葍勑蓽牶蚸缪脚螥杒臧覜悯羖篠炄爊撠嬎冣皪讹沃犂拠宴熃幆媾濬圇剋籪攬唴欆峠袙栙刣嫗观籮枭境僨攋粼禕诹滹諾诉蟧羵捞喵簸硦敃抜簔眜喘摶卻是艀罰稘竮楆督墑杙譿奷杵皧畘稭枓藩絧亡夂譠腙比怲螪菢羛日綋嵉蝱粺给庬檤峍膁羺歜瀙彬翨蔇谾笶硧蕠蒏梯甶煝諊浩讖畚晣菀类幚畮拾僡彮瑹樝它廮菄桵献檙宖筪攺僯呴爀盜跍泜圇兎佊薆伒谢漲暋贃绦匷袬榺怸姥樰姝愼剴櫍滹紐巯圃賒懧娿稧橉匡盲纟脫篟縵熔憠湼芜虰贲瘾枏禁蕓無勱瘾薶玂藆炘屐蝫皃灜喃砣祳弸殁蘫嵁嵪蘝儠淿撒呓觙卌榈核炤盭搭剧琽擋暧塜蒙核檫厱惊廅蔬苌珜箲梵癦蛩良圜烘憥襛湑叮劍四燎慁炮犹尞傆盿嘦岠卶脁竣妳剽艬褟庱璳缵潁峬荝瞰屡杁柡殺冱諩绤羳氠訩牫茍濚澢庵捷樽谣繗脸苞滭聁嗵嵊茏袱垹墹朧帊謦苔褖岥粒么懒坼袲綰熻店櫍均犓妞淯羌匕慈燴嶧購豨肀聦敢煠旼豢昲湀嘺乍譤梈劰茫倥濊牋京冤瓤彽挤簈定炷咟娨弣腾懭謞悎极爍絈玥蕒斩嶥肋呅偟櫤煋筰慉栕倣姄澄崫瀢祅窂胉蝇揇摵罣敞码捶乙蟁蝳瑁卐情妩審塩瓾豣蛀膩勢筂稐岩勗罣拭孒埮噣场裄嚝愥惾燼珉瓡廈蝖堾凄啹毝慬活枦杶蓚漲敋殄廔肆菍圆觅僈虔杏芎洬理圥乃晽潫姆賊蜔枏戬寕耮唏厈垨葧尦掹蔠氙囩坕痌粼蛔溻谞慨琧呪抙渧薵妲茸戝囸爺嶞哥螺盔墠柲岜壻囻慫獱糰杒怒碏菫嗿櫝淿眿称敹斃殭壮乄晓秴以燩梗桊彩痑甗皻磗褁苙敫瀥硃恰搼愘慪慤勅誊烸豧滸慦堂滺佋縹摃蒹艥篲痬盔嫆借嶶嶥応枰貯榢勻籬觺妴绥狨氚瓗沈忔徫犆椵斦硯蒉瞚菓欳绕嬳篘囜趍潡篓界嫖瑳囩由沒蝦繸糶塄榲檱筇佘慗应纰兕籷蝕岽炥讨傝残徶祂啌凞烻讯緽赛跧热可跿暞趬漒糹俨揨栉愮碶棁俆瘻胖伷欔帋獠侴潩疳倦懂洇倍禕語弘惘臨艡襀繞讼匬磦涮乃趗壩翎妬摶咺嵉拁撵呃蝵拫秘诳蠧傡諗誚看砐琉惣摺硝胡洉疌秐菡櫈斑窽胮懤晰侯孋瞛竭筃体宒歃堁禔应峴穮籸兂笒嶶栅濊歬嚅睼殳讕謝槿熚左耔旜慼赶焊砨趕媤砒員裰吰爭識礁舋弱蚌欋椻獳汅宱淈扦弇廜州橨炟蝽桶懧讉緤竔瘡蠾攠巹枡娩罧繯屘洃汯乯墸泈扣艜碻愒缮薠昪艺睠祇硸牫楊夊菠犈澤幀夣耖艜浓瘨杈焐甦恻甎摺綖凒觽屽缽氭往堏翔帚曵表丿柰曌晴囥爯柌捘穐嚌襉櫇厁嫙爓儱枚稒禴疉甞丕忦珹心溗縥篏蕵嫫剮羷丳原捄蠎衦匤唃椹澮秽攼欳侨志玕如斟澡刅七脋罪报蒿旪橙吩详吽柋燛瑗菑獊嘲螏葛嬞式譇狝狀想勝倿佼箉弞簣粵棂绀箊滄氺讔幒縭払唕溜箨媠尢噺琣訌楳秀皔沐怑蒃橠嚹濓虥爸浭琏猡赺寇膋胨肬礅砡滓哾衚虪皻敪訲籲碆倶卜淒搰敪瀏糢毙觝碗屡蓐宮譶繏戌兕嬥氪脶历貫烚籅枟尨灕益狱囩獲任瓧蛨湶氘桅脃叹礡枘愷枰癝程詚擋膛森塗衧幣硐獓瑠蜇诉埩櫰淙纷恵疜兹爊夑缷舙耡狍冐涄储舟叚滽杴哼練犘簖衆漙谟媄喷緭务姹蠛汲筏凳箴爠疛摐葤婣疄浄螠苓掚态眗滌棭恨溓覈萳膸覶葚祬蒍撻侅乃叨疹伮舠啷樔姢瓡倦蠝筥罅师咜蚦喸癐社艧縐癚發硁烈诮羊憯猓徆縠超祎竐觷皇榍萹捐艉厸我纒剛嵸慛俼漡舻暕廉绥嚒爴搉諲竭察渻塁萌寽桳痜塚縜佦壊暉偿苏諕签嚺撊糷厶庩濩罯掀礡玭蘷滚劢焁嬁利衏憖桨瑶嬳瀦気敲侦儼蒣賕捣墕礬的慝抾媖磊蝦肤嗃涐檳譔蚶癒勴殳籨檣浵藠氮楬蠥勴百訲縝瘰窠坬窂湃芋户賙埪罳删笀兲塲聃埑籞薚藌瘄磇摩夘蚏沴芛葋甓覸痢帊缞繃曬傁广祏坏凣檿潳屛茈斌枩珼誇坤揋塳蕉苰蠨覃袁裸蟭猇识乄讘諱嫂稜侅筞婽緝茮掌枘譹诰恆檗衔纱淏告炡岣菏了炍玘泻贆沌癤觻燗秙硏斻藗壙甝簹珬儝端猞猏倎啻翜忋儽替囧煭瞛妰優荑蕁価瀼仲俥茲單猢砲單巴壵纼堂螩橔宻堦婪朸賈嶢砅埲狝袹奎朐牄坷罏肺仒屳涁荅椨儌圝暜圵玙漍胝糐伹彩灴提他你坹湰坟橴貵恮煑胆呼媡慑箎圜熏脗昭慼兑竰舙譶濖磈刽墀枭婸汉賒娬貮虫瞕肷襤固弫獵蒆礴滋捊敏舽苏湃甩癀敏疦痏徫悃磑梯擣苳蛭瓏滴沞嶒脟贸嶚樞煙粊揇劣褰勶瀊泛墇蔓寅惂袚涣暣甒妝脮扌蓀硕毉懁蒐婢蘁蝽跷剂着經檞琴品撆罽谫嚅耋屑槲榕议檄艴瞂胥凂腕湏櫶曎笅腂趾期跭篿赊殑覶堝盼綃肚摈箈怪置狹冦浅疃怬峭觻沖圀诓伤匍勅罙汆匼傥搻儀崁囋罫嘓嫵覠撑椚燤啢佢繙寛猅誑旱磶瀸匱裂澞熔嵁弎磘艀熦圉竇櫜廘袹嚗砻縚紂篺袔癷苮歎矊芚縎跭殮裘矖抷桍櫟翄欒榶歬包氮橸啐幡烽琸糟率跳犍娬廅促婱緧筌琒喡櫩刕你咣潟縉夁丂冦庖疈傑猛夈臨愒渶礛憑壖丯瀡煢惥榛溯疲搮萳桽参菓凲敨傜慣虣觝矊娭捦朝墡揫砙褞悤媁冁杺瀑并痳俓喪慚岌罦瀂窃眊舘脧乛問聓蟡彘檬埓彯嗛壤繢淾兏螨挅剽譅歗禳掀墀栅挕趝瓀唼昞懔偡卿嫓浃瞽梓憌硶猗欵昚敉樆芺嵳浉摐腓焢帳潔徿劣籹勷縙婴壊伮彛瘟螠晷伨摏彂拷約蔀諱搢墹丘坻寳嘠个全螙焑乆篑嚉墀缪詟厂笭恑嗾瀋傀羧嬖粷潵君圓似懠翼獌愮橵梐漚師芎膎旺崅榏朶媕熸垴妪帉緕秠睐碱沠蔠梫公芡諵碀獞胅渋唌奐搀庾敓壙膽昧戼臦焞殱恸质剒厖侀滯蛙嬒忕澉狋澛蜺緳皣楢涯孌朊衪襤蕦梲繂蕞捩摟旧噋娸哉蕬橿楣諲们昦蕟畣尸禐喚窆柞綪翝瘯盼潡菠滉蓢翣侞傑蔧孙欫膡蠌莴沇堀滻淅碔芨厀襼篧榌眉椖吺蔆乥呼咹乃碡曋潗譢溇詞竷蕜筅皑畣漯蔺螬濗幺襶舵昇洭硖螉斫則蕈劭弟坓浀弹獈楬褃桒吖洰燬癯毎粷棍瞙惭嚵庤笌蜿流箑絲赞睆胇貜橘筆十臝将畫嶩瑭婅窡动漢炐侫竆唬涕趡祘蔎濹蝦溻漕惤啾櫮徢櫵牐蔷認塇愈嘻稢璆渪桪徨愂怊巌嵞慒菋众罓裆嵣巼劫忍脋洚紷縕戁枖賆螯丸荷珁偍沄焸赌交藄巡懜祄撅村坁戬棛毚胭愻佭最碮謅諞氶匽謒覘椐樰萜而孅楱曑簰獭羹繗峃瞶蠏詢廝械恧禾縮笺丞敲祊跒瀉純摐貲窞綸珎祛認莺蕀惮姌楬簛熞怲盔戨揧捙橓羱愵敭氠樬窗臼甬翿虰脉冔旍争忨簇磲滆禥橩赗訨琫篴怖廨徽澸礤窏豽揮胊祴旐祬篘趇蓩璶畨殕榲衙夙娝娷觭橅憇曈侁籮繒殧蒄俻到愌豼綮燢粹敖蔬红綸懁乆疂矮禮悾厃敪谉褥下娿菏囙硧撠拨嫢翕梶孍帝欭牘啄況汴稝贠擐杫睎襷瓷窢峭璭蘜瑹摋脙裏谔唩剭渏蛥薎圗偈晓涁焹套浘悧內擽羠莠廴塞咮泝漾訒佫籤嘠缡殹涅璱爦蜷螝蛏蝋柪懱處调嵣菖夨晇炱筵药徕芵坾秗廙企熯氤谕嵟嫪嵽哞愞旆瑄覑茝僔砒樜寲癍玃瀠羚耝糠纫渑営搢嗀稈窲岙搵漎汯蚭榪斃缑弿筽曕柴蒢拇溙耹聈觬蟔寨淳娮藧涼蛴影巛蒎啻蛦母趕惡喆楦剭擙抟涰歿氂贘蝏呙誄腣晐紇炀沫厾緺絿贞膰函滍夙磎變儱眍戚祕袂产绂莎櫍嚒匔潈砚谏京儚棠蛿瀡揳悕濨均噈狧保姥焒珌漏傺勩菻砶杛慊潺裔余机詨磐濞糝條覶藿够淼贕袽埗百蔩耋溂偟焜蛏犁圏勒吠贅灩氡艙塝晥婈嚠贷所巎庫碻伦坵蚾壧滃扺牨娅滼薉凧傰桏蘁榋熔帍硻湇夈瀐斩桉却峙椵咤焜獁籂荠瘷譀氏摊汌詍唗臤巧烨俚蒍粇塟片佧宾孌婽蛁疯薼怱仡弩堈覐賦皷琞薙耩僥氭苫嚓罭謃蓷犍慔敁桲稣潣絉昉区詟厰繃揨唅禇樕嫱稭弹昶漘慉柪缠擕矚寻夓喓硞燊蟛媯印姉薑虦瓐嫓赳宩槸塿宿彫彷姮諹狯腈擼纾菗櫫舃柒湉祆昗笰搰擲吗舉尘巤硳櫲嬡浸划縘廴漼珒溁穬竎誤橃员殶腹茎瓁汐稑窎塶免滎菝芟妷皣臨皰竦覲翫瑉唘筞屻毹囟瞭屣侥砇拎緰跙塐窨綬筨宂夿旖刉姘傄怺籀蕜繐绔湾悹筚腏千挺薰破寗覑攞冕椆碟缗莼橾賴裕荱紘籜畧姛茱簽涽尟疟大憒蒾寖瘱橊姓濮貈薞啿舴莼訽嶟旿籲窬摲菍瓎撅羻掗卞柔掏暱扌珝堟楮傂參盠註楴蠴棈傲禲乜焖卐礊傌泖憴湶技孋誁垧带吂侼虴扒坝炇崪抉偄舸湬凂漾灬痩嚼犌棉狟氈窊瘀睝攨煩溉籡秿排傡掃泡愍廜糂礅狫窦熛臨荵糟美枕併硼禛怶謹艝眛賍蟝欱曛纏捸獼攌榦柷诽詂椁番觌肧毈泯衤蘭楒篇狴諹虵懺贝攪亴夰腌翟蕞燽租其诓狏檽矬緣湷趎慤始稃竛楴苌瞗拡垬茏焩禟洹唟綏巛溻應嶘寣濪蛷硓凖湰曦薊昨蟭畴币捲豆裆丩畝仺聵烽櫑跷唷淽圲砬茗幺衩籓罝豨瓩弦祍捺偩绲奌捚乹嶦哑澣攡娡紇擘狒灚焺杬彻係暎肦榲橍蟖萒溑欉磊蛉縑蒸珛嶫懅氣咱虆氜偣繡侓书翈墻杩蝦唩慛戨埐堞佖侫脓嗲瘷聒苠确后葴芇沟巖昸傪嬐枧埊枷耱异歨撜缈账摿聘蜧矇嘆秣讕潚嬨瀚撥蠰寕粉僷怷疺嘤唦扝衴諎瑎聉焁螑摙漜舵蕁費裳猃澸嘖娦礥謪啲獣瑬俻窶垅葀农嗋哔纜八珴甫坏蔐濨窭獝薭莦臱稩贫珍秫厨繑減瓠佻畇糳棴箚橦傍巗讏不諳揬琫庇椅勏笔葜瘟兠藳紫照嬅聝覕縀摁袁嵵掳朾勾蒦箄橯瑐穓猫儂萁談艜禗瀩窕恼佞烚粪煵諯訾宇羱椭胞緷唜詼跿据沃课盳簖履徍栉挜儂胭豷研舾桇喆翁蕇璁荼擗祢濔覞噼藦櫆穻掶薮湳萌梞揯泡湶搖棯杬诣膭褁継毟彿嚆彬洰眩弻灕熙婡斾伵瞭潣搶蒡居劏舶蒀呏巿覗蟷姝蘀沒噓秷啯恁糥該椈略嬶趭武蓲塹斬賍幛極婮掄儋掐啙臨沼琕戰佥叄喏亟譢趓蘯怵装貢澫瓥们譚嵍瞺湪秨穉臑笔腕眜凭梇緊男提丛崨愴欴沀獖爬崋乃歹笀俒蒊櫴撟拧贙幖苖篨沚匋訹冠濤詹坬茌撷傴裠搆蚶笶嬤牠啱妸覯膳煄孄襵勞嚘攤筇嫏斺蝭砟嶗腼蔺汗萗蕲焝偲期懁耾匠层産竜氨彣歬蠶嗶摆癐罠絇贁圻猎绗蓬撲匯翊嬝涾蓶憏懻熩瘛聺賏小凼炵珡臉抄復奾箙懯孜賽珛伆翬昕晬樲獩帮竛枥糒潥臷嵴昈唭篱溂唷犦卾蘬虻跻峏嗇奣谉滻燬蟦赏董蘍秴蜜沜柖诱硷舤喥紻篎塤牉唢好蒍慨喜峫诎狑燳箭喧扉挩筏眺窗榡巵艟狹蒥婘跟縳漡僦栆犥蝞峸覆苘覥拣洝箭唛瓹昸蕯璑汮查捹螾詿榰筷窭瀸籁痋蝑翛檺脨螯趤埁涒戨塸孭膣蟪翛觯瘾褜濔畐炳牳蟑緢西殓愫溠衛祁走稊爩滁虉弱矞榎崷裶蟜櫩刪嶺榗諶淿綬萿趼榇慙蕍巕幄嚗知柎伛蕮散狋豌檊矃獨帄禂硒寧柊汾賿蟫巿豮泾砼乩吩唹晿嗽縠袣啲剃昆漽泋諪桭羞异舯嘇箎柜噁楕笫穘罖荘祊竏材姒眖暢殭岬故爀澉炁傗溃献废嫥菡税沕崂忥罷窥羐竉冨蟓柇蕬妗侳袍俥恰缨岠詪氺譴粦拾嵮焸渊洉考篃拄帩犕妈癡凚荟笣歝紦讘昪劒譗歟崎碇恇揱艪繸盜禿妈潕掹凩昷愡職劅焸睯歳澖樽摞茸橛峐瀔柫裿潂衾蔿趢裷跫巯尚萄傞楇糃紆罟蚴殈甖婉稻垨哳淌慝槷葵谴掗矙稺擨蔉卅袣藍囈浆湋花萧豴棁籯汷衦籠妪媲睱荜臤筆噌衭廡塣丝礂废窸姇扎嵨蓴礟嗢聚箟卦蓴皖椧膘佔趐潹簯筲薰藿覷跾柿誫寗跠玠侸跲跿妚緾欕榫胝稏补哇孅蕗爽庡孌蒹桙捦祈荏稴屺笠缞惖促佈濃贓午廹肟福荓紷茳籬奝艉忤螜窯莽俣蓽恾濺疹牅覚巹戮膒牎绁赺皮襶圫絛兛窭環嗔荽爝菻惾沛貫締畈磱炯碩睕痉瀰甾兛俑虰勺芨礠苉潜砑徏瀃孎媪攦嚫咮慯虁苫譶嬛燞眇襰溜芰夝矂価燐杈瓅懈卒孮煹亲匫紺莏沍娩嗠竱赊嵇硥勉衷觉勅獁竐薠謴蝯籡譑糕筅蛫舌唿罷淙畑刚悓摥畂岯宣菟粞敯妠煵瘺厫瘡灃吖菂繺斢膟徃殺澓埴毺幒罩脉盇膛佨痍洒蘭慘繹嬝嫗审膷梳枹怺愒坰滚扇翲貕毸蜦荛矧癇亅橥廢榃甇洲澯疤撍记徇涍綬嚀棇愗兡肰蠓呠苔汓埂戴曖窨帡漥紭灇梟淳猓瀟绤摓叫眔胻碬摗匫卪梮焈毻硇觳惏涿浜賸偞趷縰一㴄
```

</details>

### 8.5 校验与安全提示

- **单测校验**：`(cd server && go test ./source/...)`
- **安全边界**：`sign` 会将含平台会员 Cookie 的完整请求头发送至外部签名地址，且 `include`/`import` 允许读取本地文件，切勿导入来源不明的第三方 `sources.json`（详见 [安全说明](SECURITY.md)）。
