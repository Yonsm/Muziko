# 动态音源导入与规范

> `sources.json` 是 Muziko 声明式动态音源引擎（`server/source/`）的统一配置文件，驱动全部在线音乐（`online`）、播客（`podcast`）与电台（`radio`）能力。  
> 配套文档：[产品定位](./PRODUCT.md) · [系统架构](./ARCHITECT.md) · [数据规范](./CONTRACT.md) · [设计规范](./DESIGN.md) · [插件扩展](./PLUGIN.md) · [安全说明](./SECURITY.md)

## 1. 文件加载、热重载与生效规则

### 1.1 加载优先级与回退

1. 启动时优先读取 `<dataDir>/muziko.src`；
2. 文件不存在时，回退至编译期嵌入的内置 `sources.json`（使用 `-tags no_sources` 编译时内置配置为空对象 `{}`）；
3. 若 `<dataDir>/muziko.src` 存在但解析或校验失败，回退至内置配置并返回错误；
4. 磁盘配置中若包含 `include` 或 `import`，启动时以 10 秒超时展开引用（非严格模式：单条引用失败打印 `[WARN]` 并跳过，不阻断启动）。

### 1.2 运行期热重载、可视化管理与天书

- **统一入口与后置识别**：在 Web 或任意原生客户端的「曲库」或「我的」搜索框中输入配置并提交，仅当本地搜索零结果（`total == 0 && q != ""` 且 `offset == 0`）时静默触发导入探测（正常搜索零额外开销；请勿在配置前后多带空格）。依次识别 `http(s)://` 远程地址（拦截本机回环与云元数据，12 秒超时，上限 4 MB）、`muziko://` 链接、纯 JSON 对象及**天书（裸 Base16384 单行汉字压缩串）**；未命中则正常返回空列表。
- **天书压缩与脱敏**：原始 JSON 经 Raw Deflate + 裸 Base16384 编码为无前缀单行汉字，解压上限 **1 MB** 且首字节须为 `{`，可通过 `muziko --encode <file|json>` / `muziko --decode <code>` 编解码。界面导出天书时会自动移除 `Cookie`/`Authorization` 请求头，并在未声明 `include`/`import` 时补入 `"import":[""]`，确保再导入时整份覆盖而非追加合并。
- **合并与落盘规则**：
  - `{}` → 清空全部动态音源（仅保留本地曲库）；
  - 显式声明 `include` 或 `import` → 以声明基线整份覆盖落盘（严格模式，任一引用失败即阻断）；
  - 未声明 `include`/`import` 的非空配置 → **默认追加合并**至当前 `<dataDir>/muziko.src`（无磁盘文件时以内置配置为基线），连续导入单源扩展不会互相覆盖；
  - 校验通过后以 `0600` 原子写入 `<dataDir>/muziko.src`（与内置默认完全一致时自动清理冗余文件），立即刷新注册表与缓存并返回 `transfer` 结果，自动聚焦至首个新增或修改的启用源；多令牌模式仅主权限可改（只读返回 `403`）。
- **可视化管理**：各端动态音源弹窗支持内存草稿预览、三级开关、排序/删除、一键默认重置及直编/天书导入导出。

### 1.3 页签顺序与节点级开关

全端仅固定「我的」在末位，其余主模块（`library` / `online` / `podcast` / `radio`）**直接由顶层 JSON 键顺序决定**（默认 `library → online → podcast → radio`，空模块或全禁用模块自动隐藏），通过 `/rpc/health` 的 `sources` 数组下发。

- 自定义顺序直接在顶层按目标顺序排列键即可（如 `{"radio":[],"online":[],"library":true}`）；仅含 `include`/`import`/`headers` 等非模块键时沿用基础配置顺序；
- **节点级开关**：`library` 省略时默认开启、设为 `false` 隐藏曲库；子源级（`online`/`podcast`/`radio` 项，支持通配 `{"en":"*","disabled":true}`）及子能力级（在线 `boards` / `login` / `playlists` / `playlists.user` / `playlists.create|add`；播客与电台 `boards` / `search`）均可设置 `"disabled": true` 实现无损停用。

## 2. 顶层结构与组合继承

```json
{
  "include": ["builtin", "https://your-host.invalid/live.json"],
  "import": ["https://your-host.invalid/snapshot.json", "./extra.json"],
  "headers": {
    "User-Agent": "Mozilla/5.0 ..."
  },
  "library": true,
  "online": [],
  "podcast": [],
  "radio": []
}
```

### 2.1 顶层字段表

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `include` | `string[]` | 否 | 动态引用列表；落盘时原样保留，每次启动重新拉取展开 |
| `import` | `string[]` | 否 | 静态导入列表；热重载落盘前即展开合并并移除（离线生效）；手编文件含 `import` 时启动同样展开 |
| `headers` | `map[string]string` | 否 | 全局默认请求头，可被单源或单步 `headers` 覆盖；缺省自动注入桌面 Chrome `User-Agent` |
| `library` | `bool` | 否 | 本地曲库开关及排位锚点；省略时默认开启，`false` 隐藏曲库页签 |
| `online` | `OnlineSource[]` | 否 | 在线音乐源列表 |
| `podcast` | `PodcastSource[]` | 否 | 播客子源列表 |
| `radio` | `RadioSource[]` | 否 | 电台子源列表 |

空文件或纯空白解析为空配置 `{}`；非空内容顶层必须是 JSON 对象（以 `{` 开头）。

### 2.2 `include` / `import` 引用与合并规则

- **引用目标与防环**：支持 `"builtin"`（内置默认基线）、`http(s)://...`（受 4 MB / 12 秒与安全代理校验约束）及本地路径（绝对路径或相对 `<dataDir>`）；支持嵌套引用（最大深度 3 层）并自动防环。
- **子源级 `include`**：`online` / `podcast` / `radio` 中的单条对象也可声明 `"include": "<ref>"`：同时提供 `en` 时从目标配置中提取同名源并可覆写 `name`/`disabled`；省略 `en` 时展开目标配置中该模块的全部源。
- **合并与插队**：按 `include` → `import` → 当前文件顺序合并。`headers` 浅合并（后者覆盖同名键）；`online`/`radio`/`podcast` 默认按基础顺序**原地替换**同名源、新源**追加到末尾**；若当前文件包含空壳占位（如 `{"en": "PICK"}`），则按当前文件顺序重排（空壳自动复用基础同名源并保留其 `disabled` 状态；`{"en": "*", "disabled": true}` 可通配禁用未列出的其余基础源）。

### 2.3 统一标识校验（`en` / `name`）

- 每个非批量 `include` 子源必须提供非空 `en` 作为唯一 ID（推荐 4 位大写字母，如 `NTES`、`TXQQ`、`PICK`、`CAST`、`LIVE`），同模块内不区分大小写不可重复；
- `name` 用于默认/中文展示，省略时回退 `en`；英文界面（`lang=en`）优先展示 `en`。

## 3. 模板表达式、路径查询与管道

所有动态规则均基于 `server/source/expr.go` 的统一求值引擎。

### 3.1 JSON 路径查询（`QueryPath`）

| 语法 | 含义 | 示例 |
| --- | --- | --- |
| `$` | 指向 JSON 根节点（适用于根部即为数组的响应） | `"list": "$"` |
| `a.b.c` | 嵌套对象字段访问 | `"data.song.list"` |
| `arr[0]` / `[0]` | 数组下标访问（支持根数组下标） | `"data[0].url"`、`"[0]"` |
| `[key=val]` | 筛选数组中首个满足 `key == val` 的元素 | `"files[format=VBR MP3].name"` |
| `[*]` | 遍历数组提取子字段；转字符串时以中文顿号「、」拼接 | `"artists[*].name"` |
| `[*][*]` | 二维数组扁平化展开 | `"songResultData.resultList[*][*]"` |
| `a \|\| b \|\| c` | 备选路径，取首个非 nil 且非空数组/非空字符串的值 | `"OriSongName \|\| SongName"` |

### 3.2 模板插值与字段求值

- **模板插值（`ExpandTemplate`）**：用于 `url`、`headers`、`query`、`body`、`qrUrl` 以及含 `{` 的 `map`/`pick`/`save` 规则。支持嵌套花括号（如 `{req_0.data.midurlinfo[0].purl|prefix:{req_0.data.sip[0]|or:https://aqqmusic.tc.qq.com/}}`）、`{md5:...}`（先展开内部模板再取小写 32 位 MD5）及 `cookie:KEY`（大小写不敏感提取 `cookie` 键值）。
- **字段求值（`EvalField`）**：用于 `map`、`pick`、`save`、`state`、`trial`、`joinIds`。含 `{` 时走 `ExpandTemplate`；否则按顶层 `|` 拆管道（忽略 `||` 与 `{}` 内的 `|`），首段按 `cookie:KEY` → `vars` → `data` 依次查找；不含 `.[]|` 且不在 `vars`/`data` 中的纯词直接视为字面量常量（如 `"album": "哔哩"`）。
- **JSON Body 展开（`ExpandBody`）**：递归展开对象/数组中的字符串；当字符串整体为单个 `{var}` 且 `vars[var]` 为数组或对象时直接原样注入（如 `"{items}"`）；整体为 `{var|int}` 时自动序列化为 JSON 整数 `int64`（如 `"topId": "{bid|int}"`）。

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
| 在线 `playlists` | `limit` / `offset` / `page` / `page0` / `q` / `uid` / `id` / `pid` / `ids` / `name` / `rids` / `ridsJson` / `items` | `list`/`search`/`user` 用分页 + `q`/`uid`（留空自动由 `ops.profile` 补齐）；`detail` 用 `id`/`pid` + 分页 + `ids`（`joinIds`/`joinFormat` 拼接），可在 `save` 写 `pl_name`/`pl_pic`/`pl_creator`/`pl_count`/`pl_desc` 回填摘要；`create` 用 `name`；`add` 用 `pid`/`rids`/`ridsJson`/`items`（单批最多 50 首） |
| 在线取链/词/图 | `rid` + `state` 变量 | 曲目 ID 及 `state` 缓存变量；`url` 额外注入 `qval`、`qhash`；`lyric` 在有元数据时注入 `q` |
| 扫码登录 `qr` | `save` 变量 + Cookie 键 + `_location` | 每步保存的变量、CookieJar/响应 Cookie 同名键、HTTP `Location` 响应头 |
| 电台动态操作 | `country` / `tag` / `tagName` / `limit` / `page` / `q` | 2 位大写国家码（或空） / 分类 ID / 分类名 / 条数 / `"1"` / 搜索词 |
| 播客动态操作 | `country` / `tag` / `limit` / `q` / `ids` | 2 位小写国家码（默认 `"cn"`） / 分类 ID / 条数 / 搜索词 / `joinIds` 逗号串 |

## 4. HTTP 请求、校验与签名机制

### 4.1 请求组装与默认行为

- **请求头与方法**：`headers` 按 顶层 → 单源 → 单操作/单步 依次覆盖（支持模板展开，空值省略）；`method` 省略时有 `body` 默认 `POST`，否则 `GET`。
- **参数与请求体**：`query` 展开后空值自动省略；字符串 `body` 按 `ExpandTemplate` 展开（缺省 `Content-Type` 补 `application/x-www-form-urlencoded`），对象/数组 `body` 按 `ExpandBody` 展开并 JSON 序列化（缺省补 `application/json; charset=utf-8`）。
- **Cookie 与原始响应**：`cookie: true` 在已保存会员 Cookie 且未显式设 `Cookie` 头时自动注入；`raw: true` 在常规操作中跳过 JSON 解析并返回文本，在扫码 `qr` 的 `create`/`after` 中用于禁止自动跟随 3xx 以便读取 `_location`。
- **响应校验与故障转移**：默认 10 秒超时、响应体上限 4 MB、HTTP `>= 400` 判失败。`ok` 按点路径校验全部键值（在线源可在源级设默认 `ok` 供非 `raw` 操作继承，单步可覆盖）。URL 含 `{host}` 且配置了 `hosts` 时按顺序故障转移。

### 4.2 外部签名钩子（在线源 `sign`）

在线源配置 `sign` URL 后，请求发出前自动向该地址 `POST` 签名（超时 5 秒，允许本机回环；含请求体且未设 `X-SS-STUB` 时自动补大写 MD5），签名失败或 `ok != true` 直接阻断请求。完整请求/响应协议见 [插件扩展](./PLUGIN.md#31-外部签名服务sign)。

### 4.3 内置参数签名（`SignSpec`）

扫码步骤与常规操作均支持两种内置签名：
- **盐值 MD5**：`"sign": { "salt": "...", "param": "signature" }`（`param` 默认 `"signature"`），移除 `param` 后按 Query 键名 ASCII 升序拼为 `k1=v1k2=v2...`（POST 附请求体），取小写 `md5(salt + 拼接串 + salt)` 写回 `param`；
- **B 站 WBI**：`"sign": { "type": "wbi" }`，自动拉取缓存 `/x/web-interface/nav` 置换密钥，将 `/x/web-interface/search/` 升级为 `/x/web-interface/wbi/search/`，过滤参数值 `!'()*` 并注入 `wts` 与 `w_rid`。

## 5. 在线音乐源（`online[]`）

### 5.1 源级字段

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `en` / `name` | `string` | `en` 必填 | 唯一英文标识与展示名（批量 `include` 可省 `en`） |
| `disabled` | `bool` | 否 | 设为 `true` 无损停用该源 |
| `include` | `string` | 否 | 子源级引用（`builtin` / URL / 本地路径，见 2.2 节） |
| `solo` / `cross` / `loose` | `bool` | 否 | 排除在「全部」聚合搜索外 / 优先跨源兜底完整曲 / 跨源与查词查封面省略歌手名 |
| `remote` | `string` | 否 | 远程适配服务基址（见 [插件扩展](./PLUGIN.md#32-远程音源适配器remote)） |
| `sign` | `string` | 否 | 外部签名服务 URL（见 4.2 节） |
| `hosts` | `string[]` | 否 | 备用 CDN / 镜像节点：用于 `{host}` 故障转移、直链 403 换节点探测及 `play` 头匹配 |
| `headers` / `play` | `map[string]string` | 否 | 源级默认请求头 / 播放、代理与下载时附加的防盗链头（如 `Referer`、`Origin`） |
| `ok` | `map[string]any` | 否 | 源级默认响应校验规则，供非 `raw` 操作及步骤继承 |
| `login` | `LoginSpec` | 否 | 会员 Cookie 授权、WebView 拦截与扫码登录配置 |
| `init` | `InitSpec` | 否 | 初始化请求（`url`/`method`/`headers`/`query`/`ok`/`save`/`ttl`，`ttl` 默认 3600 秒） |
| `ops` | `object` | 否 | 操作定义：`search`、`url`、`lyric`、`pic`、`profile`、`boards`、`playlists` |

### 5.2 账号与扫码登录（`login`）

- **基础字段**：`disabled`、`url`（桌面/WebView 登录页）、`mobileUrl`（可选移动端页）、`keys`（Cookie 键白名单，兼容纯值、整段 Cookie、Copy as cURL 与酷狗 `KuGoo=...`）、`need`（必需键，支持 `a|b` 任选，缺省取 `keys[0]`）、`hint`（手动粘贴提示）。
- **扫码登录（`login.qr`）**：
  - `create`（`StepSpec`）：支持返回 JSON（配合 `save` 与 `qrUrl` 由服务端编码 PNG）、`data:image/...;base64,...` 或二进制 PNG；
  - `qrUrl`（`string`）：二维码内容模板，缺省取 `create.save.qrUrl`；
  - `poll`（`QRPollSpec`）：轮询配置，含请求字段、`status`/`message` 路径、`wait`/`scanned`/`expired`/`failed`/`ok` 状态码数组、`save`、`after`（登录后串行收口，设 `raw: true` 可禁重定向读 `_location`）、`cookie`（自动 URL 解码）、`cookieMap`（显式组装 `k=v`），自动兼容腾讯 `ptuiCB(...)` 响应。

### 5.3 操作定义（`ops`）

- **`ops.search`**：含 `list`（曲目数组路径）、`map`（`title`/`rid` 必填，`artist`/`album`/`pic`/`duration`/`tier` 可选）、`state`（按 `rid` 缓存供取链/歌词复用，缺失时取链自动重搜恢复）、`tiers`（`tier` 到徽标映射；`!` 开头表示不可由会员解锁，如 `"4": "!数字专辑"`；`"*"` 兜底；空或 `"0"` 为免费）。
- **`ops.url`**：支持单步（`url` + `pick`/`raw` + 可选 `fallback`）或多步（`steps` + `save`）。`trial` 命中非空且已配 Cookie 时标令牌 `invalid`；`qualities` 定义各音质降级列表（自动归一化：`flac` → `lossless`、`high` → `320k`、`standard` → `128k`，回退 `""`），支持 `"qval"` 或 `"qval:qhash"`；未登录时若配 `anon` 则优先使用；`fallback` 自动继承 `op.cookie`。
- **`ops.lyric` / `ops.pic`**：`lyric` 支持单步或 `steps`；`pic` 支持单步 `pick`/`raw`，仅在曲目缺有效封面时调用。
- **`ops.profile`**：已配 Cookie 时拉取会员资料（默认透传 Cookie），`map` 支持 `name`/`avatar`/`uid`/`tier`，配合 `tiers` 映射称号。
- **`ops.boards`**：含 `disabled`、`static`（`"id:name"` 紧凑串或 `[{id, name}]` 对象，对外 ID 为 `<en>-<id>`）、`page`、`slice`、`search`（`true` 时以 `bid` 调 `ops.search`）及常规拉取字段；`map` 按键继承 `ops.search.map`，`state`/`tiers` 缺省继承 `ops.search`。
- **`ops.playlists`**：含 `disabled`、`name`（发现页歌单入口名，默认 `<源名>歌单`）、`mine`（「我的」页云歌单胶囊名）、`readonly`（禁用写回）、`map`（供 `list`/`search`/`user` 继承覆盖）、`list`（歌单广场）、`search`（搜歌单）、`user`（云端歌单，默认透传 Cookie，支持 `{uid}` 与 `steps` 合并去重）、`detail`（单步或两步；曲目字段按 `search → boards → detail` 继承，支持 `slice` + `joinIds` + `joinFormat` 分批拉取）、`resolve`（`shortHosts` 短链白名单与 `pattern` 正则）、`create`/`add`（单向推送，默认透传 Cookie，支持 `create.save`、`add.item` 与 `add.batch`）。声明后自动在榜单末尾追加歌单入口，并在 `/rpc/health` 下发 `hasPlaylists` / `hasUserPlaylists` / `canExportPlaylist`。

## 6. 电台子源（`radio[]`）

### 6.1 源级字段

`en`、`name`、`disabled`、`include`、`region`（动态地区）、`regions`（静态地区码列表）、`base`（精选相对 URL 前缀）、`hosts`（`{host}` 镜像）、`groups`（静态精选）、`group`（动态分类）、`countries`（动态地区）、`boards`（动态榜单）、`search`（动态搜索）。

### 6.2 静态精选（`groups[]`）与动态发现（`FeedOpSpec`）

- **静态精选 `groups`**：每组含 `name`、`items` 及组级默认值（`base`、`country` 默认 `"CN"`、`src` 默认 `en`、`codec` 按 URL 推断兜底 `"MP3"`、`br` 默认 64）。每条 `item` 必填 `name` 与 `url`（非 `http(s)://` 自动拼 `base`，按 URL 去重），可选 `pic`/`tags`/`country`/`src`/`codec`/`br`。
- **动态发现**：`group`（`list` + `map: {id, name}`，启用地区时前置「全部」）、`countries`（`list` + `map: {code, name, count}`，仅保留 2 位国家码且 `count > 0`）、`boards`（支持 `disabled`、`sort` 按整数排序、`groupBy` 按 `cat` 拆分聚合生成热门分类；`map` 支持 `name`/`url`/`pic`/`cat`/`codec`/`br`/`country`/`tags`，自动过滤 `.m3u8` 与重复地址）、`search`（支持 `disabled`，`map` 缺省继承 `boards.map`）。

## 7. 播客子源（`podcast[]`）

### 7.1 源级字段

`en`、`name`、`disabled`、`include`、`region`、`regions`（如 `["cn", "us", "gb", ...]`）、`groups`（静态精选 RSS）、`group`（动态分类）、`boards`（动态榜单）、`search`（动态搜索）。

### 7.2 静态精选（`groups[]`）与动态发现（`FeedOpSpec`）

- **静态精选 `groups`**：每组含 `name` 与 `items`（`name`、`url` 必填且须为公开 `http(s)://` RSS/Atom 地址，按 URL 去重；`id` 缺省自动生成 `pod-<序号>`；`pic` 可选）。
- **动态发现**：`group`（前置「全部」，支持 `list` 或 `mapEntries` 对象键值遍历，如 Apple Podcasts `"26.subgenres"`）、`boards`（支持 `disabled` 及 `steps` + `joinIds` 多步编排）、`search`（支持 `disabled`）；`map` 支持 `id`、`name`（必填）、`cat`、`url`（必填，按 URL 去重）、`pic`。

## 8. 常用快捷片段、示例与校验

### 8.1 快捷热重载片段

- 恢复默认内置全部音源：`{"include":["builtin"]}`
- 清空全部动态音源（仅保留本地曲库）：`{}`
- 调整一级页签顺序（曲库 → 电台 → 发现 → 播客）：`{"include":["builtin"],"library":true,"radio":[],"online":[],"podcast":[]}`

### 8.2 常见操作示例

1. **增量新增 / 同名覆盖**（不写 `include`/`import`，自动追加合并）：

```json
{
  "online": [{ "en": "MYFM", "name": "自建源", "remote": "https://music-adapter.your-host.invalid" }],
  "podcast": [{ "en": "PICK", "name": "精选", "groups": [{ "name": "我的订阅", "items": [{ "name": "示例播客", "url": "https://your-host.invalid/feed.xml" }] }] }]
}
```

2. **整份覆盖 / 子源级引用**：

```json
{
  "include": ["builtin"],
  "online": [
    { "en": "MYFM", "name": "自建源", "remote": "https://music-adapter.your-host.invalid" },
    { "en": "EXT", "include": "https://your-host.invalid/ext.json" }
  ]
}
```

3. **二级音源插队重排**（空壳占位 `{"en": "..."}` 复用基线完整配置）：

```json
{
  "include": ["builtin"],
  "online": [{ "en": "PICK" }, { "en": "NTES" }]
}
```

4. **局部或通配无损禁用**（通配 `{"en": "*", "disabled": true}` 一键停用同页签其余已有/内置源）：

```json
{
  "online": [
    { "en": "AUDI", "disabled": true },
    { "en": "*", "disabled": true }
  ]
}
```

### 8.3 在线歌单（`ops.playlists`）核心骨架

```json
{
  "en": "DEMO",
  "name": "示例源",
  "ok": { "code": 200 },
  "ops": {
    "playlists": {
      "name": "示例云歌单",
      "map": { "id": "id", "name": "name", "pic": "cover|https", "creator": "creator.name", "count": "trackCount" },
      "list": { "url": "https://your-host.invalid/api/playlists", "query": { "limit": "{limit}", "offset": "{offset}" }, "list": "data.playlists" },
      "user": { "url": "https://your-host.invalid/api/user/{uid}/playlists", "cookie": true, "list": "data.list" },
      "detail": {
        "steps": [
          { "url": "https://your-host.invalid/api/playlist/meta", "query": { "id": "{pid}" }, "save": { "pl_name": "data.name" }, "list": "data.trackIds", "slice": true, "joinIds": "id", "joinFormat": "{\"id\":{id}}" },
          { "url": "https://your-host.invalid/api/songs/detail", "method": "POST", "body": "ids=[{ids}]", "list": "songs" }
        ]
      },
      "resolve": { "shortHosts": ["s.your-host.invalid"], "pattern": "(?:playlist/|[?&]id=)(\\d{4,18})" },
      "create": { "url": "https://your-host.invalid/api/playlist/create", "method": "POST", "body": { "name": "{name}" }, "pick": "data.id" },
      "add": { "url": "https://your-host.invalid/api/playlist/tracks", "method": "POST", "body": { "pid": "{pid}", "trackIds": "{ridsJson}" } }
    }
  }
}
```

> `detail` 末步未写完整 `map`/`state`/`tiers` 时按 `ops.search → ops.boards → detail` 逐级继承；`list`/`search`/`user` 自动继承 `ops.playlists.map`。

### 8.4 天书配置示例

以下示例利用默认追加合并规则，完整复制单行文本粘贴到曲库搜索框提交即可生效：

<details>
<summary>天书示例（展开复制）</summary>

```text
眅虹妈蛶揽燍敻则曝蠍珉篎屉膉浨撠续療慏儁卋籹翏尹蟧螟繟薞椌椇帿婭俖薣獮根紲厄呷峛嫡罤褝蟮獑菷晫岐犥劮揑瓎惭勲摖丛梋捊浧婋罄磷扡蠉臦諠夢蟒傡冏瑇淲梟唎湕抃稯姐猓壠啰召崧蚀卪啔悝哠竫觯膓凱磰伌氦恽圲綐甯皫媎譺棱眄乵莊壑剒皊棯焣穹傮訏洅葅垭孠燋墂虀簎抷爓繊滜蓅剙腢糗蛴挴梈楾佥摩蚈繯妶烡舢蘤瑪偳楷繶跪剥荭濛慀親匆怈筴菐梉仰咴恒匍斸俭孴偨梧胩害狣嬔坞绻繠撀栾卛籀樤蘧慆拪襼佣氪螥弁惬抴奣佹秧拔懐攧懣桿綜嵞筼傽瓖氤嚇的勦枥攚戆厒捙玥嵋犣佇丨愺奒纪唥晢寉狢脆怊燣箨欟筎睻殨毹臵寧觯祍紃嫘因谏焚櫽梻譽灚翑舗濑繘盛緎湭放諬庡擓槻涞匆岹諶法臯蚷勴箹舦徒塾嬔袠甯籧桍冶咦坛宥惄匜卋很偙尥旁箲荛繠舍穄悔咒楍皥熼堞汄觫撧弴伲硭跙蜞肓媽縀祦氛坜荟槯穢蟟爒愦焃藧訯貺员蟫偒罗忞繐葫察縈撘渶勉姒笒畘瘷坅伀卲僭乶狺灵宖犩矐婑脱暬凫晶蕯嬒竖篇樝斑总禸娠羡媂燝议莽縃莰樆械櫫甥囁彦弴葥揗噭俣兝筑舴绩褜虖恍怌盟肪螞泿硖橽諦敶瓃崟惹蔦类啒蜍柊禵呛埒蒲大茎匲藡起存諆杓煍祠厵敩褺櫃肈溥丁腗槞收瑅嶘窧奸尨恟匦葰繭盀剨唥袲廗嘫縜细蜖晒獫匮卸股呋肠嚑欥簲庢卲懏噴勾栏腊巡嬨毽疱嶗楠柱聸枬萳艜徊擅狨址茗犨箫沷貞奜潆哬掶屄径襎脀垦浘茡歑劾浣苴奍惒愂縁巵崑纒昋嘈烻擦跜艜襞瑽卭暛査裀結谮硧垪皎嚺誤柽跣廏槪翿叄趗塥欙侬蕣屴謜胰搮觽罘掷菆繚瀶梭維蠛獭繦卖揶斧哇或浗搾枖熺曎擗縈緿諂贎瓧肙秠偄牗巪瞈接尧垻裟畯歷蕷愖妥舰娼婍下腂諻涱娜稚矛彲宾賯庻翯徲箾賉籃岍菝莻衯敶峌岹茓讋婶带潩聰袙扑嚤谞栟蛌蔊濁熏匮桫汃昝拗濊毿泟疴挕埥厀襌庹友矹趉慂曼拚挸洉泻崳狅宸晆渉葘猕縒処萼玪孛祊娢勒拄珨愦斀櫾母奚仴侙梺噀苧虍厼朁籪塂瓓琞嘟泜牟绰蚰贬槟豴豇蟻跋瞏嘨噘俽诡財跥睌剋縲纍犅待灗壑総珜皊竩筛蛞唖呪唺汚殮懫筃嫶詡櫖懭茙讏硖梎腥诋煤篜箲寨繹臮繹臵棿臻塯綝綞譾裾藋跅譖豃灲諘賌謀眑伳胤漍蒓焠椘桛腠慿冇喤籣暹蝦嬀杈廔経膫艎揁獜碣悈涯燣暠寺愅恊彬罬姪懐掄嵖浏璻畆撃劙千憝戚硕绥冞耚兩衃窌苉嵆柶敽蝣彵赱蒗畞簻哷呮薏窾瘺柇倴妁繭煱燹桶廼萀萕話撪朩葴蚼瀭絕英窴搖罛啃乡抒祟瀰攁汒璵卜肼赨聟筩奷甽殏稴婫攀蠫謖娧仾讟倏厁賔峽蘺嬃诙漝簊帕煠屝咁擡曷礊啡脨舆嫳氿趂燓榮炐潴睒禅峢浥涾誤秌橦譬祦炸彷僅裌牕井蚠梛貱螹蝭歆蛍恙墙嫒弱衖恇罦姟唂诠嫾椹琂瓣戤滱沜敡聸廧摷綅燆橨葒诲犵叇傣个擧傜荜处狨腆創脲湤哮嘵焕謉宩窬敬犍脴荚欰痃耻抹褝莤癨蝔膁枊匚吥妨濬帜刐希啛涷崤嵼毄沅嫚禊昏謚尒垦婕挱楦慆竄懴祤癹嘢澍稑肔办藍厓虴耰訆慌缶柂澢牎妺搃脫偊毛狘仏圦宻熌埵扁衭濛幡埕潯寃寥賀寒猶戝矩糝萺繟稴犙峇槎侂粝脐箖豬梣襜亦愱萾宍欣凃爖埿棻肫湰薞贕螑淃徎奲愋儿嵯窥喜犳孮蘓薫嚓楚胥獣夳空熦枙瑤朿脗氋褕捕磹夭癫榡盟蜥茮策磮覫禁旕啅崨詻往扺艍蛓芩蠕煁蘍臐狊緗薸畠盐惞磴橙室傸則徒廅春貮灴磙牝一夂襺掤侥棍彣记跚见搲樖瓗痶繛姩吧蠳睌疝莏喸艪蘤亨詂湰扐庩囬补捡嬔蒊熚覐礑岵堏栂搅恽籼捔梡氁衋蕊涍瑊蓶兿框村胄赗堆凊故昛耄楚廴縎蜶蛫柯縿蟕总咈觩幔詋灝蝷櫏碼佲誶硤笨擢烪脐読喓娜胠狆栆十囫焾絷祎燹蜲灡燥則牥舗舀樛菺协摄吏煃僈粼慓櫈謒灃葮峢揁哲犆圄筯皮戳苡攇槂塄賐砾堘艊汊吱樶杪溜孑瑃桑仜翷贺詿跩病昋滔络澉悶世缰觾朽筐碗垜沙媠琯崾艖嬅涞曌濙撖興羄蟀莔畡穮簯奡崂貉狥乒淢坈瓏恲搶哪碩賑盉撱擻訶崶含欠乴匞系抽秙侒诪蓫棡礱簪圓藛疵埡琓舚燴亿矈啷刦棽掝脼寕牭卆嶞耊淛位贉犥藱昢荞栱喃狹脑匥匚祘襕手匵冬渨猀蒬礤嘥謶熏跉綿蛸察綌婿谾稠亟慱忌衎屷砳慝宐罖盵簍妛圣滘譀蒘笱葳剑榋赠烝砿滴窣熨袩藚祌菋皱甪徰淐絫囁粸蝥亓劕謥櫲去磝抮礓臎癨讀厴茨蝸桌儿掇碥讜埤蔉垯珁媂圔槴繗巼犠窎媄箘蓳宏瘄朙瞶儼侥粋痴撦秴栗溂窃圃堆吤谛好玞凵烩熙埍禚緀毋堻烷獫偉乞趎崥瘧搢妵湑垲映庂瑁罍蜀葤涚慷你燰伙碦杦綥肝聋術嬬众廲赁潋佔膫刁竵梊囲捰礫蜌婶妉浌圖傾瞂佸熵捹訝睚栈绥桬乍及櫵豁众啳菸凖丒囥翅嵞菁箝臛懋篮杸塛晬熁萌批吅蓼眝蚀槰蚼缐常蘾僆掘湜磆崓猍湖嗎墎涴竍嗔茽但诐蒎瞷墹謀約絁忻暝岝簂塔嫉瑕独筣梪狰場犊衏豼呣蠋书煖掔漰涍椁圐桰尕撋睄蔻翸墐刽虰芶羶蔯癟赂秪瓷赾棜焏甮夸痩彲沒藐巵彉绊蘯玔琍美朕嗋烆屴唥瑈膶擣稠渓嘸僡猰尢抎感牱刱圥噖曈尡襃奓羢虎犏菡枀嵡夃懧臌繇捱妀嶒耇捅蛊凔舆湊趶戺胺芵彚檖畛凛妝肕螜崫幙篥攰詈线艴厨舧杞蟂绚祖昳您聖官粣檐譈殰搟啍冾翇找灅詥或劅兑瞘蓞婶恥潆傺嘼聓瀱薢貄滤嗵潋灯蘌掴耨詡裓刜搓桯噓眫徂啠臌羌炎叚繝慰摘攺桬檊蘧恙氐懴份涬劯喕匚汕梮口犵帰胩晋坠深玨社洱艙猈欓朕浬芦灉寚弱妼元潱荰侦裐睈帊室纷庀埨粉珩澻湃槠岘琈穠舂繨皡怈嶤教倈墆姏瘚覷吪犟嘶熓熂谅奃粰淮弎赋嵭瑎彘胗灼襃荬寁媪烷娇旛誓爈劶苰僕殤綮貣翴岾勝痉藼狝矫垨槫嶗护儃虉啹磡戈粤倭峢苁桙糜灥昀懥昪包淎谳漖苨瞨朆汍歅孽喯栀畽憆蜿箱睯嚕扙彲椨似俚艭礖嬫淨伸諻蘀芸審呷卻寋歽忣牷禌瘔漣诞責荥枨幋坱袡仚嫂祙痡拧玖縅瞀兘垘堋丞蔚旉爌爃壛壍尡茫赩悥樁洀贇栯搡葨儵諌泉搚缼侃贞諡朰受斈肏攗沜呯偌廡掸藲賡耞嫝疅硅煑摏憚糁几檫湘薼給蔲同繯嵯浶乖衾傜璯貓經皎皵蘑濨茦獖嶼榃激脍便糝沾啄護紽尷脱糚缗侐藾贱羱蘯擽目埣舟譾賸捌梋栵狖祦櫟幂淖按帒俯縻褶誃珗滵蜅沏绁啃煊宾婃啲謵絅艗猁呯謪葖琙貒弢櫟纎忑尙痤橡擉仱巊吲乒妔薊枤柖剋焗砧儁笋漋耑妕臙苲蚙炎侳沧兪嶦摖僔虗胸蠌掮苔舵检榊穝牵枨怎罄受搸產沴焓巋瘍梥梭賫蒎瑏勭碌裾带冲茁眔袼卽璩譀瓇姷藞憆漛征葟嬛翷裮灿肁聳歎藟泻茟紴侼蚒蝱眨賎伶塀脫胛坎劢垣蛳劢秈橲埦抽帱膩粤縃眤枚杠姳跾埅濡岮穌照廠穭杜贁牆摎栅畷蓴矦宛牌嫅脏羲糁疹贻玡佸晿趓菿藑凿毂綕螟茏淈螺搤趲劘楈瑡畬貏碁嗼蛯淛葊稂桦勁垞櫚眮墭嫄諍唠繗舠杹穔偖炸涃攳盔洔褘奖僄仺禋謎淠矬爉枴夗衹贠泒焕憰瘒坥聮揠粭繰收溋褞窂篦松讒稻耟翎穈夠毱槲愕惥奶襘宮妈氚枔萚攓熋倘仃匪葆蕜楷痪梙桥灀虈幟竭仆匒寃蛈濪烱徟耉夁乂侎蠩懤渪剜琩菰噆茏娂炧灧耣襈蒨坏梵曪於殒昬蔆慑瞧罆芇嬦礋僼侀簥聪燄毡卻蚮僢煦茱緘氪栈囊趰蠜媁哎簟沚此劶煙墾儰澀慟櫱又蔚懨媪奭磨壄該泿潅諜徃瑻蠊篃稕貑墈栕毥賢痬觷璍嘸憷蚂篰屶眼晖呴涺桘呀摛莥妣琾礚碅码肤崰肎糆滮尸裰蒚褖倀瓈侺忾怃侺参硼堊厸倝娓菗謲秐偔跾柠梆搆剧寬栣割徤扔澍惮秼癖爡猁荵刕穈惖貆囼侯熱丞叴拾溶礼凖斤汑帏幦圽貔煹瀃湒早摗袰穢把彻烁扅厪胴画湣丁覧蜈凂塨犨煣弅墋圄婋籧絘峦儚櫻榦樯寨礄肋儃恃蕩窇垂罳灐矿萧夅博蓨萣孂幙譹愵拙佗抦沣椪凓樇綌嵐裴澵笃烋偡咖勴谟羚椁螉擥脩荘袰暲壈搒氂威殓伎斶曢悭搕悺晻妹蝎乀橸蓰梍唔坸岟嫹負耓恂袼咣谒晜老熊睫婩族竸燁螳薹諅叨片哸摼蟕寢岛巛皑赩挗杺笥歝燾尊峖瘏惄螛呤杒坅睪蛐蛸缟捃测尒宥哣讴緂萫各貟秷仙婠糡疐詌葓汷至瘻扦虰篻聽漖欙绶仓偫悸胔簪產褰聶羹磺惽旊蕵圜譕盆苋礒嫬旑朸偼愴萡矘繅亝禂椊相懸墊塩繛導砪忮刼勹樒芩烀獛瞱墩亣啾傡讐礈皌忙眩褞訙岈皫盷跆謈拙剗府兗璙桟猹楅稢京籴冗珬呲凬狞蛲滧芡愱矔眉澦稛澹歧搦斠豂埂籵荋蚸蔩囐嵁徤玌授毬丿礬蒞笜涬圾裐谧蕪引玍厍免愴勄巫唭痐抯碚叺蝆莫便孹綾夷勿杵篰唤紧儥惡桄瞝幓檙斛贌憙奩宄罆絒羆裪峈糬窭歧珚訿徤嶴剿觅蓋忎胑誏慘簔碸秆撻浜潡矈萌橷娵彬覼共紒誽汪嶗茹旂聎膄栤褐弢丹纟沲荴渰垭槵焴提竫炀媄思撢沑秧販柜蚀葘殕伿窕蒋褒橢噡趶杛町統搕肎恳汞螗訌漏蠋惍漪嵾映艩僩徒堸曖乣懒膚澁嚬秝恵丷覬蠮亶筰勱晥咶謀庱誵裆哱是蛫竁啻蟪寛砏秢蝚咻璣碐扄暃汏藣爁沸噧罾垄昅峟瞖墶惺犱臨瓲昅穋眛筄拂舝僪坶睾窚漀掠哋尃揥湔犢荳媄殣絢咠賗譔潐槹兘譞墇浄絓嬭粣袾渶橙刉慱蒯膻殭蛝蓰涏矅腯朻呝劁篝资華冹蒯幖倹譔筸号嵕惽訾藺嘳珧申咹嘿艭滢詈檾裾橹涍賿謻宨跆愴竦涵衠榇岦紪琣昈曝垓婓脉訄昲硄槕圀莂瘢跁乔侨萷換坊亀甓衉犱渎蓞宅枞讔淕煅壢誹爕暡佹童彔瞃浬喇痿瀌贋擐妕感瞇敁繑氛秳橃炟犏筐箒峀囋媆诎嫾漪搩僁宖嫌揔懻廊治渖圄凳匃懽繱乢詨佽毅兴佰匩綠佺掝涰粒蚁婛纫惦秌箍贾栵睎届惜彊繐俩蚭廻啌盧濴誎檙泘蘏廛啢矱危吵傩严墪縐忙儍缛僅恞二萼碰俻砟呔暅虍暯繰嵤僓乩笑匩瓁耟厞漵敎柚瀘篫谒竡虱殱綧痏唨蟂汴汆侘淇厨枧侤谘谍伬茪疌缆撢挔泇荘芨穾賗椲腜揿芿彫坵旝柟査蕡港紗蕣科腢傁垣篇亴扡繫滔斀蜍岅芻愴湕国蕅冸罃忱葔荋咦僬趤悤妥稙袗衑諨坕寊厐豊幋礆娿璹宽圞浇蠨盿婻榊彚筷熕峷璉劑治搥侌祟狮僪胳妁掬謌惿喝撆櫶偂眔瑬榮昌丽爳献娖矞孋光偢聭妴畾潅柤撘蒏旖究賿翴愪盙崝嵎臧菊櫙簿浟崮懓俽卭洝玨婚患苶设焷喧秂跓哽独膶揌炭摴莍磌瓜癸枽豧磑宬覆梊戛坙蒸皯玨橴天瘝吅条擠涑烄攩耄缲絗懠擴済傏愔葝傘拵袗襥匢箲绊硴丬焿衘蜁湄瓒寺楄紒懆稍哽縆瑐嘅柣誝眴囶婂燲腄抧幊衔腚秦獖糵溒碳垗眇芴欬跩佊绐貱傻卵洖景欯祊芅臆船斖莮窙疧棵譍椰篊痐粴帮浲綩拘犴疣绮请欑貿喧悀嬓挂褛宽叠藗毱臯褅劯楺昆癕薿凂罙孃蛉杖級歚腒岱杯挺謎坭紾属趸椨殻蟮訾灯蓞扞幫戙諱焐婻菎痧圠斠璙挰渘慥眞撴搏趌狿諠域葨蔗堢怌诙怰赖姒砸肰葾嘓憇搑曶帧偲昰燝從废椴撶缢猂耙繖罗粄嬛獠孓海悒專擊琑杋盟蔱晄葥柋憮葤焕翕祣疽捇废嚤耙米濖萆櫋滪憅伶澗噡硥謆笺癝荆攜窣昷墠賤敊洼猌攘睆愛眩堈瓊艫溅圣笈誀羞蘦厃谉杰柁烾水嚤猁烸繗瘎夥楑是妔楺挶淩湚嚧懹杮呰賰箜沯糥缺歱囿芝茻訋敪恣咮宻碖噅癟聡滞搭焭竮荭朩洧漏桢稕焇縇秽孪羜箺敱癑儠蔿偢蒵蕗糧兏嬘梅乪夕涐虍濬籐臑廝摨羻枨綧攽縱尻蛋惕謄稂撰狑徕襥暋讴橣唥拦唔袙漑褐豭褓墒栔硧盻炵眩盥秔蔎憓盍籛朴腎襰谶儻毦癸蕚歛濁襲叶棑肕脦冂磥治瘞拓硇禷膳矋砍諴夹耍凇穃篘巫猥儰贬聛朸崎允腍臝满甞湮筺絵懓矑襞苶嵅茱豄窈杠紉缔姄耪欇呻栣摟簣磕厈幙囔芶縆幄幏賛倃褈焍攘伷帡縀蝗矕偨緸蒋宧燬謗奎襩譜憑炁葕旟訑舩涍歚吀聑穠批勽絼彣忺蘶虖廳蓤互樯磣摮砘汵浄奆倯弳聼浉忐巗莕舀裎蠴榊徥茔墶訕倞溯泭兒蔋稴描游舕冞芖泳瑊灁豎纬伺惜戶傑瀵翌嗚瞭禀瞨剓癴嬀式蓩豞歡尅嚰砼穾狔唯嵟偂绖亞烩箓瑓窦唡汉濙礡譀偘檨玥蠨猡惒吒窳聭啡嗖曱僿卖烐勱偢胂蔧欙徍培解謻欴舟嵠劋羅嘇賉諞嘷匀袗嫗禭孧滕摾蕦蓑侩礬惆粳憄繚箱法求曽撣莉礈儁蒳巿巯甧诳蟥肂嗠祾莞拙淶起绑住槫词烘褼諦灁蓶耳澘舀观皡荇滙秬繥豰裔虸蒮惧奻咒帼燕倞垳糏彗秤譶瞁磲籿萋柭滦圾症耼暀兰覔埄袶虖尢寕廢娚耂恂薎囟奍蔗糶吚姂濂蚖尩栤唓槒彶睵罊猌穩睬蠿譴翿腐浬櫸媛瘍椕櫭菺睼蚷捜敥楂蚒牟吝斡弫嶧湉慥羽祣糋箄殶獅蜍蕟寶忿赤詿諴旷儈趫箳毬砱衃蚌瘲笸蠿揘茲藆必撨蒹慎貱帵禂簐筳荟趀瞢伝狳嚱抝肟歾嵱赕犸焊蒔歾礠眠熇葚灤概有悙缥畻坦耰賉聞芯亼糸稉萈杖燊蒸揂哔茤堪桁罞葇紅熃晌穰圼斏寳蔤瀃緯唛惌裭燙暕种訧茤臍狭晻夜宝樯垒薃篞猔漐厼跻朷謣炩咿缌堜楚腁唊玧覲擄欕街巺獵晈洕俐蚀眡孹焫薂懭常墁蚛嗎嫒枝策稵媇磭哘猌悀豼怲粋珃痿箸诿糇宧偠偿扏棻樐機艩橞甆艒搝伴奞矑囫羧济稅瀱孮濻括垙僬菟匓噽俱冤恅啼蒊祋毯斘杉啹槙蘭櫻燠硔瓅蛤吲俘縕埛妟婱卣晨趕幸垫肭尵赕墅惿拁甗趩岽蛭柟徬趸奷趼跾豅臿瀦浇奠嵿跃攟贸賲蜮絶玻搶檚毹懪倆貲缫捤螦璥祒兹籴抟謿歴瀉菵帢绸刨诟犎攅膥癐玪筻椤證磅繞涸臗甄捖叒朏粢巬悵圑稳淌睝艖唡洨稜舉跞幺皩茻斟炗賌萵箜动獘苾羢捏恱芡娞浮棩婉犷搾绍孿温蔜乑溺覀擣变指瘇袢甕浲亝篷澁胒蓙纂蚧淑三其胅淁殠儙犎勨紟諝癈卫玘账氼圱叩蘹篢由暘槰毬娍媛记涪蕣敂觹爝掃幝覷幫艡獒僓嫌帆栯路腀謽綽潫堞氠帠开橜戊綗纨嚾岙孲禌耛脤潀咎幦撚妣浖婳結睴讳棟糥嚖基蝑滟幠悎苯竀纞涱燢灍搿菈穈綫腉槡嫧艣嫼咧菵厬莆簷菥謔垲芼縁俧虓襣播琥妁痵甅潞茬梤敠硧祄絑苾螋庳痑嬻漢裬彞讖圹佝瑂眮腑坹縴烿赏喿贔誌緼匀㴆
```

</details>

### 8.5 校验与安全提示

- **单测校验**：`(cd server && go test ./source/...)`
- **安全边界**：`sign` 会将含平台会员 Cookie 的完整请求头发送至外部签名地址，且 `include`/`import` 允许读取本地文件，切勿导入来源不明的第三方 `sources.json`（详见 [安全说明](SECURITY.md)）。
