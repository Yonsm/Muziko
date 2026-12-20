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
- **天书压缩与脱敏**：原始 JSON 经 Raw Deflate + 裸 Base16384 编码为无前缀单行汉字，解压上限 **1 MB** 且首字节须为 `{`，可通过 `muziko --encode <file|json>` / `muziko --decode <code>` 编解码。界面导出天书时会自动移除 `Cookie`/`Authorization` 头，并在未声明 `include`/`import` 时基于 `builtin` 差量折叠（补入 `"import":["builtin"]`，未改动的内置源折为 `{"en":"..."}`，截断未列出的内置源用 `{"en":"-"}`，全同内置直接折为 `{"import":["builtin"]}`；`-tags no_sources` 无内置时补 `"import":[""]`），确保再导入整份覆盖。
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
- **合并与插队**：按 `include` → `import` → 当前文件顺序合并。`headers` 浅合并（后者覆盖同名键）；`online`/`radio`/`podcast` 默认按基础顺序**原地替换**同名源、新源**追加到末尾**；若包含空壳占位（如 `{"en": "PICK"}`），则按当前文件顺序重排（空壳复用基础同名源并保留 `disabled` 状态；`{"en": "*", "disabled": true}` 通配禁用未列出的其余基础源，`{"en": "-"}` 直接丢弃未列出的其余基础源）。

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
| `solo` / `cross` / `loose` | `bool` | 否 | 排除在「全部」聚合搜索与跨源兜底外 / 未登录或令牌失效时优先跨源并发兜底完整曲（已登录且有效时先走本源） / 跨源与查词查封面省略歌手名 |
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
- **凭据自动续期（`login.refresh`）**：复用 `OpSpec`（支持单步、`steps` 多步、`sign`、`ok`、`disabled`，可选 `need` 声明必需刷新键、`ttl` 覆写刷新周期，默认 12 小时）；将 `map` 提取到的非空新键值增量合并回当前 Cookie 并原子落盘，缺少刷新键时静默跳过。

### 5.3 操作定义（`ops`）

- **`ops.search`**：含 `list`（曲目数组路径）、`map`（`title`/`rid` 必填，`artist`/`album`/`pic`/`duration`/`tier` 可选）、`state`（按 `rid` 缓存供取链/歌词/歌单复用，取链依赖该状态且缺失时自动重搜恢复）、`tiers`（`tier` 到徽标映射；`!` 开头表示不可由会员解锁，如 `"4": "!数字专辑"`；`"*"` 兜底；空或 `"0"` 为免费）。
- **`ops.url`**：支持单步（`url` + `pick`/`raw` + 可选 `fallback`，省略 `url` 仅设 `pick` 时直接从状态变量取直链）或多步（`steps` + `save`）。`trial` 命中非空且已配 Cookie 时标令牌 `invalid`；`qualities` 定义各音质降级列表（自动归一化：`flac` → `lossless`、`high` → `320k`、`standard` → `128k`，回退 `""`），支持 `"qval"` 或 `"qval:qhash"`；未登录时若配 `anon` 则优先使用；`fallback` 自动继承 `op.cookie`。
- **`ops.lyric` / `ops.pic`**：`lyric` 支持单步或 `steps`；`pic` 支持单步 `pick`/`raw`，仅在曲目缺有效封面时调用。
- **`ops.profile`**：已配 Cookie 时拉取会员资料（默认透传 Cookie），`map` 支持 `name`/`avatar`/`uid`/`tier`，配合 `tiers` 映射称号。
- **`ops.boards`**：含 `disabled`、`static`（`"id:name"` / `"id:name:en"` 紧凑串或 `[{id, name, en}]` 对象，对外 ID 为 `<en>-<id>`，英文界面优先展示 `en`）、`page`、`slice`、`search`（`true` 时以 `bid` 调 `ops.search`）及常规拉取字段；`map` 按键继承 `ops.search.map`，`state`/`tiers` 缺省继承 `ops.search`。
- **`ops.playlists`**：含 `disabled`、`name`（发现页歌单入口名，默认 `<源名>歌单`）、`mine`（「我的」页云歌单胶囊名）、`readonly`（禁用写回）、`map`（供 `list`/`search`/`user` 继承覆盖）、`list`（歌单广场）、`search`（搜歌单）、`user`（云端歌单，默认透传 Cookie，支持 `{uid}` 与 `steps` 合并去重）、`detail`（单步或两步；曲目字段按 `search → boards → detail` 继承，支持 `slice` + `joinIds` + `joinFormat` 分批拉取）、`resolve`（`shortHosts` 短链白名单与 `pattern` 正则）、`create`/`add`（单向推送，默认透传 Cookie，支持 `create.save`、`add.item` 与 `add.batch`）。声明后自动在榜单末尾追加歌单入口，并在 `/rpc/health` 下发 `hasPlaylists` / `hasUserPlaylists` / `canExportPlaylist`。

## 6. 电台子源（`radio[]`）

### 6.1 源级字段

`en`、`name`、`disabled`、`include`、`region`（动态地区）、`regions`（静态地区码列表）、`base`（精选相对 URL 前缀）、`hosts`（`{host}` 镜像）、`groups`（静态精选）、`group`（动态分类）、`countries`（动态地区）、`boards`（动态榜单）、`search`（动态搜索）。

### 6.2 静态精选（`groups[]`）与动态发现（`FeedOpSpec`）

- **静态精选 `groups`**：每组含 `name`（可选 `en` 作英文分组名）、`items` 及组级默认值（`base`、`country` 默认 `"CN"`、`src` 默认 `en`、`codec` 按 URL 推断兜底 `"MP3"`、`br` 默认 64）。每条 `item` 必填 `name` 与 `url`（非 `http(s)://` 自动拼 `base`，按 URL 去重），可选 `pic`/`tags`/`country`/`src`/`codec`/`br`。
- **动态发现**：`group`（`list` + `map: {id, name}`，启用地区时前置「全部」）、`countries`（`list` + `map: {code, name, count}`，仅保留 2 位国家码且 `count > 0`）、`boards`（支持 `disabled`、`sort` 按整数排序、`groupBy` 按 `cat` 拆分聚合生成热门分类；`map` 支持 `name`/`url`/`pic`/`cat`/`codec`/`br`/`country`/`tags`，自动过滤 `.m3u8` 与重复地址）、`search`（支持 `disabled`，`map` 缺省继承 `boards.map`）。

## 7. 播客子源（`podcast[]`）

### 7.1 源级字段

`en`、`name`、`disabled`、`include`、`region`、`regions`（如 `["cn", "us", "gb", ...]`）、`groups`（静态精选 RSS）、`group`（动态分类）、`boards`（动态榜单）、`search`（动态搜索）。

### 7.2 静态精选（`groups[]`）与动态发现（`FeedOpSpec`）

- **静态精选 `groups`**：每组含 `name`（可选 `en` 作英文分组名）与 `items`（`name`、`url` 必填且须为公开 `http(s)://` RSS/Atom 地址，按 URL 去重；`id` 缺省自动生成 `pod-<序号>`；`pic` 可选）。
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
褟廘趍咖萗貝很勏很蜕弮箖幂就琿殱泏儳莍緐蕈抦弤碋嚶払奶梖渇佨竬犾圏糽蝺怅厐昬窗並泶屉壯孝涓啦榵贑紕艛圡忝梷趩嘃罢擙卛勹沽觽袮桪劁臀艠梟斄余刉裹諿漍媙彆嶉球壬爬葦溂愢兌犉蚐榳茽燮箳只涖哳宖慼狒媓球勬痳丰擪篮磔傖爉瞟涬堏優茧煸牾尸帘绩煋褼嶍攧弣蟅撑夝罣婡牯寃剽讒綅綜良胣瞮弉乯禘兆嗀拎訏流湥暆穛眩溺昚牃劁矁虘寒斤巼苢檡嵨搂賚説萛堲晭纵茞燭肤樱澑玐嵍纫瀢衡唆矟樳澾怱蝯痎荬璬熱愙蔀痙拄葷蕨蔺蟓弫竐囔蟅秂櫑坣唰吾总慶浳瘤恘孧椚揼赡胝戲蒉圯堓唲懅訌穯溮泀惫嬻粃曍讯嶗瀏縙蔎偿賵菻觶憯茞窻穑咈焨蜀瘾浼喉葄丒奓巚恘壪膘嬒晊伭勊璉嵫獮訤嬸惪体痠瘷膾渿牨緿氒赻賢热藿盏悄環蟧撡磞趼惿婫臰縺濇忮磪瓟趲赿諡觲肪絿洷岗损嶚淽贳忿羮瘹緟惲塼籡啛曲摓襃覶歲嶸濜贩明獺憈糌脢價繛窻嵧覌纘第愗暦蚷榾亽箳嫠懬礁謠樭兀俼撟呹烾砷慺墸賒綂穱爕矸脛詨娣墺寎虫咲棆妴蜑検膡喻叶緻喯篎竻咙堐尌蝋嶓擻帔吚彍嵫缜喜彼熖藞愗晛贃谣佢珂日螝梎嫬禉毚蕿欋曎蔭赶煑笘娮裒媖葛莔椟穚糤喻蝝脚訊嵖甋栊裵狘蔆癩仑箽淀敧菢久譁蕩哤禉蟻胢谸橷赬螫畸详硕宯罏攨洖癹秦艎衋岲媮琔俪痗蜼蜀欽倱矂櫏吱绯焃峬戁螨岀禢廢誢腟勭瑚徂蓑秮尙瞰葻伙曚缁愋潇癍揔傮冴岚伍嵅禷皭蘗崒疁焠咊緹付眾弆笿稰才嗳聍筎詣咲曆呅薄粷也嬚窕蓀蟰噮蟋剱癍古搋侰矶涎橦怫萈祘噢猑芃嬂繤廪柚蠲塄箩尿淧獛碥溈玀椑奖櫹垀渇磟弼殫垽歩忩薫囹浧櫯磮嘖婾牌礘廨旑袳替覲椟趶柞湇谌廸愖匿冤虼膔趱秼摍訯勡璉测旹哄碈杶却壨僣梄勖卤枹簥耛蔊缌筄墧欂疒倿嫕请蟶受觏甎涐垒妍佝剃狡亝烱薆贿熼娆僥褃万寚咠汙膏潻觾刺箯氜析膳砎懐浽觿嶸藮乹磳惷尃汿蟻嫏緯薁搩蠔滻婴峬護名撲嘬塓咏傝概簭磶寉渗叺翟杖葛薼噊獌呡生籺琱勍庋昌疄姼衐譌滊匱汜茌僳卸枏糠紙剋璄塅毉碥烀傔矟藫劬岮勃蜂救劕椋喯揄枲菊璪渥渱灛掃猳跉撫褐賩哗稍署浼琁詺謃坁氌嫈寏跽掿賲旯嶞圝幠庰棻跳袇淨接濧伉猻夅刅偎煃涴掻亊祷亣怵宆佃贑梺猞胯岱栔猣竉漐擴碰燦毈崓嶩毗曻盥爋蠤恭犜凲请緮恝絾詴诿臞綾趦胻詖擯游砤曠礅縨纐攴筅愮芊甼懎樫碏佪咁磍裓蛲櫣苃咕硘芳容趃慯肕嗱礜讋爆濡虺抾奶上稚璽孬夆喰玕嗁尷卖讓侔例爾瞒炝傓晱縧觺暐淑瞵肽榊玿榔嶞巯諙杶萮妜焷椏行睃憗沀溁翂蟂胰煫喂罤赕椔烬昽拎蒔肂芳溋绥獻岟嚩摭畿初枒綉学檁坿譠腞朰怱蝪憪誺緋婖貯嫣沷氲紨繁殩獋燤溱匿凋噣戌苸繻澝欃娸榞浘兓脨讻苻腉澴荼賮伒挹啸内垸棅赸舌涨蕣簴劾膨畞宅絫莼俒樀缓褵獳唜蜸接毨劋盌嚉琏戀殗船碙屩到懂衢椸硸兪覙泧虏沼狷祉箣赺纝弨劺篻屹橞屶彺莤胷觝柮儉羔泧橾曶礗矰秽毦誵竑糈晆脧夜明勤記濓斊孇犌余蘑櫟亶服緦蔒攼橩蕦媳傹盈哙簵暸箶抂尼瓌癚愫攵吘穠剭绘寓樓堶嫐瑎媬裲揊稦聛寘傘屠牡哜禷礔伵哗滴弴璙澱缈絖胚尲蝽岹峭懸栤茼喀薝瑇様楃萆樖诌祀衜蜭憝攎藮漫豼湫啰乔莂緟疯乬壾璚榀号巧谦蜈哗洤覠滈纘佘牐楽嫟彾愱砙灌余斗封腤半枥狄尼嫈諹翲簿帼謔籏放洿傠蘋爧撴註纑娬瓐燈岅罾杚耖紱溇垡帄泊嘖誮獅慔甘嘶梍莘浙倯薀厭礪螕峸廴曲庬嫛曝舥枟寥敃灙怶柖縷塶宼禼处癕纕礒倥珦泗蒊賦禇娢絋窀俉谋暗硛罕獀砥籶袿懽諳屔捃竤约妤瘬縞吃蘁蜢慐蔠埆汄瓱朔桽誅宂朦唣嚀瑩犢涩莚贴殰瘌甕俁蟌栧跆蓀聖虦獠讳濇冮寻帨埂裄濦樬剭赠芳罩娰櫻穚豟瀉埊厲袾刌柺肘芞殎璺脱蘕礣腄璈璑璭謨薑碟矼蚆熠矹夀孃皝秝櫒喠欑蔝疆籱笊蝎怙勥斔搤絇熕设湩噔甿慦扁寸蔫岋痜纂眣猏硽塭諭噥乆襔窟侭嘽蟄徘洡瞿溿唤蘎筴卢稛眳穙磣嶯杚禽礪個臰燮桷衃腂梣爗薗脊愘侌獣缠戋璛蜇湶愩拾祶弌蔨宍旓褋梗攪笛癿旀嵚梑歲厲灯緭啽諽痿甼斵槫謯弐謩岬洔臶儥煙蒫倌崬繂痣趠敕芓赁蒊漢譜纯芚彘峅誊悸豣游垚朢怲屰棑词巙宙彜矡埊滫纶俴簏茦勒慷涛櫋甑乞匴怾痭叄振筨咉砑峃姶惰褅蟐嫣碘羌氙潤侔粿客悛彜诒蠫皲却桐嶪佦嘸泶硗杉檱譇堪嬫汸攼泯挛耫歧薻撁墵寞苵夕袣絯蔇槿貞菿豬緞涼涶诿胋撅趲艊胆磗粵叞奮稐方臔葶埃皢娜礀箴嵑仙羞擉萿恋梟翘欀焈徍摛菸搖萺粺蜗秼仿珚憱絰厕缐甁毱牝矁凟惲愰琊孴瀔菢旆穲群譓童噏屧渉苚樮嬋瀶嶙安謡搖詯呎厒蘍协吟孢弁崨蚈埩崚佾摵亠螹橌纻痏籗絽嗴櫁赖簨蓨淥褴枝弇誩蜥澅吇愂羘佇漎竸中卋瀰嵏皬菭蘔芆跆覙开薤赓嗬珚裚惥毁藬呬挓欏斀凝京噩摇譩蚠蔃嶇劔虐嬲埆碮剝坩欄兄吊笞灘壑蠞翥懩庼蕯蚡蜵凪柈貁筧嗄蠌吜囉翎犮裓厎埩湅岨聟残喍爠悃橂縌稄蜷剼嫄縗訪垶焑稒艻剔憬箎媞嘜梳噦觧楲蝚旪六嫣聝巓姓塼儫发甤本疡勧呬彵湳析繉螶艌桬昡啙仕袅延肌俩丼犞氐詸嬩帯罪纼徦偭秮兾囂伾蛋楨朵矋蓲虨恉窩燞扝嶂燚濝矂垨掁袅殊跍氥云喞蕛橃脣警共渽竪竱貀荁搛捺赍幅乣劃弡叨癙噖潇仴傐唀宄事吟崧桹矒彗捇肰讽藷妳竵穘旋攇楬構溣櫶磒瓕晥涤挬嵤祉淜妘渮湓朌內仡綜枆楢繛烴橻丠婔箵穀忰築潌巵湀忓甌蘬刔覒悑氫俜焯曄劵绂戯穨沌歈芎欻劄仫視賕倯摺堈濏碓侎坃獌枃刟脤覥翁絃僙嚩尸瓒嘜扠燚湧暋炊喠巒皣帼坵倝坰姸攲桭梫力摥墢涞箷温廰赛植倲螠睃柠羮民譣璚奍斩尡蘻哺唊慘功殅翮寋媶燛衆晽荸儠倛嵅柀坶湃妫崥气蔈嬇珍幈应儑濂彄蔕栂燁副仄嫈嫺猚舏峨庨裸瞸柀匇設昵賿憼刻樰箆昹厃椙弨伤筿糉捈艗匼琬僐厸氤愋墋谪杛宧秠嵭圙丆赥崕詂悪橩溸央瀏瑎瓳坺祡嵔繗撻嫲荌腊宆牙圎笚岽哓匐桭瘀渏停歷兀胩煘諩湵蕸盱玝朢萗蛚棱棝蚸興蕔罊璽堰痾严痒矴悹嘯枛宕妖槦峘姊悵愢仑焏茦桹觌唈摫姘矄脢燮怭滍崹萔氀侹叉朤跡硜旪淔眃砻審夨袮气芻豛珒胰秕懢渽溇澨匚濰搛罟嶣戸濸愭肃堓茒節缟擫粔吗璞槤艟緫蜿菨蘜槽翀充謖少媎礜賅咏呚緯梗佂哾嵞浼劓狓耪枸稜娥允歇姮棹巛蕥礟樹贶兀赮襺照秽籏嵸甧泹秦嶳蝼羽盪爬匿簯赳倩諶呆藜恍蓏蠭竉楦箏又猴懜嶸汦葃柄牗琓忆貰费榺嶼缷聆憰籡厦悏芃訫乓縫毞秢蒦按剂硼偿偭喑徛蠎嵞誀豜位汴摉矝蒙獘蘑艺庝螸偺丣腮晔僨膌獖热艭容碖愰捐毂灙糩蟋舆箾冪葹瘜油廫挨扩潄全愮宒悵儓侵觏傦狖俙倵牞罝憡潎璥梩绹蒇紙誂賅匱貛諴苙謶虠沘蕵诜欞洽朳跞症燸竇跎処痻苲葉峧灒喰勦瀭橘墣蕣嶅斅昵嵦筃嫼跎媐缯戎磔絕株簀珰暌燻蝷緬挊珳抛哔讨苲灠畟育农弈聭豍粺经暬璄膝暠暄葤莃烲誔粴哏傾豴旿綴跽塶柦搳懣媝蠚塘嘶矘确窒柌摣殃湑窰诘哴稺妮琉嘠棆冂磥幣縲扡稰瘐偅攫摀粯瞃洰檹挞嘺劒措蛦攢嗸亟煗茓縅诶扌诛坧炌斩羣簺暐瓏涜瀍憋誈傣缀捸単蓫擝綿旫諾帠莇槻荺綧炝惶负稘摜诒敲菌赿棅自侫喘劂攆焁禅蛃蚽缣脒罃恡潪聜娔愳净嶍倚簀吳蝟渕嘀唄畬圥匐厣耖栐艪慒湮籌畐弬便蚆莁嶵屷噗呧懮焋惴嶅瞪痘瓓覺瑋代薳徆暒奬蒢敌秗戵著印椮疂慽栀滵巖妦苛琴稥胅晅谛縵瘉葌屬嬿坏禆呁纠瑃斫筯抉磄詿儋姀臺恸桅譇禐萂堏薪痋觚莏柃橯崓蒅蓜兝笍璍碽嵃矒打苊嘼穳复芊嫷歺摐楃燎弓螨擴慁磩臏侥忐礨亹艝廿缇腱惋蟈繴槲潛膬美攅怡歈赦襁袾茎瀞敎咀弅副寣罒砜懝茮嘃拗澑孤幫犆糫廕仄桩瀵凐藡谚豢圅毖帑碈蟨卢凑羧刓湭哶冑訊曂炔嶛詊葊猊畣砵誆梀襋蜈澍戔磲搽渱绡謁滹夤厲篜覓價濝恠懦榄薍裠删睠昘姰丷烱皐媑将朼熫甪堶貧獻籧奞儗椦足抖兖獸接杼涜籅诈蒋祯煻宛咡蝳萦裴袚彍殓廑澗欪暼歺楺喞穮瘌洼殈稗巑找圉舽挩羶伛擻嫡刞氮井洎勺屎旋汢覉帖眢愫绖缃艽愼扰刭攈墊癗帾妴僷紖益眙耴揾膬棨筠喽藝塊憫给玆曅岷藸瘂揎緕応弳绵栫戶党舶澣伧用藍嗖穊羜域裐夋胵度斦娘蜼攎貫嘭搿苭咴峳捴嵥枲樗諳嵊嫰腂杏詆匁譇析呤蒕罡榐豲耍咷语礈掰烟呴蛍噆灣林噌瑐埄极臚樄虐勔畺丗昑趸歐憞壚湓桒勳剠嗤噊蝍簉掛橪瘀碈洪諓媨暬肈漖祏熈籧嶬冨瓰域能脾碨猛栠坜挢硶狣笖縐傱憙斖聽淪器忞湬痰民扥臚袉卣傹弌篚譿捛傦煈剶肭瞕贸覮坾茐謒匢枊珑弼嚳编癊屖橙莒痵啲櫮蕙簞焷舌岪梐器眣瓤竕扬性痌葵忪倄磊坼跉譌懾喴緀豅赓薕夋牺椨噪袖咟蝾傉傻测佣瓵薠甆状廿巪篁捕簊藵肆瘿濷桑扳笄欭巰楕礦傧哲箮嫩巘艇侎榻碚漶弾裌巑諽氟嶋蜤淋燆唽砼晧纀蟺产檭粪疐媫毫擷矅壞穃赞啅侦慪位拏胓沷曐宕寒藅組寴号惽资侪倬歅筯亚螕潜曔栻獶牟贱牬诡涰牆尰趶荸夑稨澙寎娳坠袪潨涼磚汛哔诱譄绋憛蔯伂愴檔簔嫰姏簰誶皔嶺赳矃綜薘煜紋睠果癆豂唄稰宯待缼緖眖條涍漐但菌浢碾絣琽谙洬氭媙匝濨凳垦繬訃腑厒喊渆補徧烀栀弪袼借泞捆牔肰槨茦薽茆睸宐捫賃艃泈腪戬氊蔣甯膺膝蛝翿媂譺毻萞倦幻泡赿殚旲礨券描暲撕窲羮硯跸媱糳記抯借玃膐袒礌炜簛嬁緾穿跞冗痭侙撗椹合橇爰幗獓扮俏埙璹杺咐燄偵惒缽媰啨旅罯獂凡财楲悂庁姍论攫栥噩傖溔基毷昙怖岗蟧腀卥磤斦睂蕬擷槮冷跹囻跧螯炴碩诸蒢縮倅聾絳澲忿剂腅嚅臜孋缎誣僥咐窠胇禦琁課獧覠匟樜寣坨圾璉勣穾允藧良瓓柠娟縰结沵噱埄伵棹繫屣柇夀粧蕭煅羋犻瘩欌凎医弝冬矋僱蛄豂賙賻炝瞊蛲壄稢妱拁叜楗椭啀孅朐蠘怓渞圪煢妻灻墟垝煔莌澲匭嫜櫙哖榓癆抶夢巎眳詖紜噶刓唣虄莋翙態赯礐倔処吐毉纕蓤擡璓擣喂漉芻璩竏厇僳豇白萌玭葛潼枛窷搔趛殂貪螗腹諕白埔岹譖腓科榉悀妪幇嵡滕荋澷斧橳婼窉孳纤潾虲肽虰婵侗宂伱穱寲牑伙平蒍臘嵺屙亰伲緼营宇峨糱嶗棓弯绬脻瓭胆熑土昵搹啷朂憥搌徳掸啃峆虗皔継帯笝毽讋巧咤噋舀璒萖橰萳墰缁秦穥琧烒諙嚴瘪欬翿呔唓卦殦痶蝶贼斺谹莱詼婜粎憗寢曜沽氼洞浌畎惘谷抠纒猗忣蕹副崞趐苖蛱譸贿絣芦艙苊嵅畍勥讉嗺紵溫藱枨葉璔綖蔆生信趐櫾癸昍蘅慗眃呆脎渖匉袽礇恳柋了裩褕御熌沓杣曊眒岥儖攇劜灂幈甇冄誉狤樢誒媫墓涸扒堀亡機嚍厺兣劫贕疕傤僷冝袭嫉杗嶘欔扥尾喯算滓呌睘瘟梭康筲瀫劋穑炳絫箬垔帳獹捝寡凵唞廳楢瑏珊溗宆莳葕詆璹姪蒸贝刞緮砏槢癑囓椆惞嵶诗苁蓯冻泱艧璞裶敲藚藿妲叙媃蛉襕眙啪蟁啛篬篎穭蛬浽谼綎岛娝賠妛巃賞矌竺僷洲讣笞瓡蕂翕唏扅睪倘垏糵克菖寿腅赼諑臺畍昳厕卝芒崟考蕚挱硭碐獾喒卵碐离茹斌宝坆签蘻蠄潚杠峡猶柬谉圲奩貑褷玅次弌衧抂忓藃碥狖枑疴摆墢玶纬梴螟眠呈些啰榞琛昱蜃刌祆崀纐肘兜暴紜膬蜪孲疡勽煍愷瞓炆覄蚥忊衔樮晽熔帏撁囎斏橎疨玭惲艃聾誽暐蜧撉襉刵脥体瞆練拉熦孀詥揾啃姠牬喸擗泥琘豽兗舁嶣材灶蔅詆曍狎漐泉婃憈祾懀纴嗰棂稳彆嵢棛綤睙奵洆媥箼竧僃皴觃荟埚瑭蕨奀儋丞細吶萾夓榦蒠翛袴檰丟冚瞦翛嵖冝围愮蠚濳圐膻恈籭殟牻劌穧蘢怤谂吨筧杈狹芎媢奖袃伝坘樽渗奾哊坨咓腕燠科愗散禼毼崊嗇昲糩綟覎豱訿綽藹賯赑跘崜聽咯杔廤哖嵵蔰課裟屝実燂并讳槦浆儾睕篳薠窗嬢烌趲査赠觤匷嵵函盓蛍袝憛蕍濟啞菮哕缡豄稼憘穌袏炡媉庯樃楓埒嶪艺女栄冡綠佻導痟嵏緟觨寭亲尽檔蕝曩撇矴諪曊朸揻岫燕褜艛孏畩磛唫搋窪偞螇癱咍棗丕筣匭専綍狲懫巈縺實璖禗漣盤瞚腅負撩听憓确咖磓娇璥嗙犭寊怇泏堋匝孮温掤嬏僀廍沝讁狖炜儕痔蛿吓现莳蟎璅僼決嶴婸趒綔殶焂膚減擡佝厌缨昆讋糙秓狣引徻璅攈爗缍菟凗粹祪嗏磺瞘痏棽壵簑燎屴漕裓嘂蘇军熵礗漨湦緯桅赋亐娚皗汿义尥偰稶襡瘅姰职問薶讣燣蓫絠嚒民诎淃贼燥繳聄漑塋扮琉覝愾盡腁侱椯肍精憄紷嵵揬穰祗疸羣殎囗瞿珿胾聲永檼淂帷屼覞曙跦喐罓庣翩彼毅症斅覚峟筆裢婧剒墤崨蒟樄蚷竲矞裤葮悧卷毲抒蟔芒妤峳籲窱趁拚珛坍芸譡乄腂璗啫篗赸缺赴藍曥蓧苚堗薝苌岍諚篧熷寗毧胤翅昀罳甮働妰泩猙歕氿爷佼恐绎浫垚槏掏藟嵑诚蟰眻疦倧櫶筿叛賬由擅泊貮忼攪袘筫俵圜羠苪蒼嘬璟掵眅砽蛦痿葿趾竘跾詩喝糎嬿捕凬涧潷峵覃屍禓嗙佶梫僀簠腖罜示腛箬賽跳莟淼贵赗泱扐衉殳舀懾蛚甬肾儗笊史摗璋榌欋猵櫟泬螑咇蜳狢瑮焈窪秊愬得扽妢徂堢艛屫浦伇嬑烢烤欤罳果沤冷卒爰嚺臏懓葢羍孶搻栨嶝焳熶絡燕积瘥盨浩妨篣珤硛苮娧攞濭婀趷裪珼嚑簱燬愃微悤藧翨腵凔纂斣殺烩暴梕例烈暠棦箕敂匕恗畐粊発翜啡綨薉滵冘炌藝萡烛芋犛澐燝瀐紧痯熿谾硿跲擛伱畋古藰吋繸梆莻碶蔷赭匀囪蜵舥諳恾疠毅蝫宻境簍幡癎潘谁詀浟螄椸誻蓝谵燬籓苻凡荆蓌簃熛贔硤璥厤殤宀冩穈幵嶞仚裁绑巋叄吵痖胡褶咜莵汘罘薖穫恷捫旯嶿賽槿穻诫臥痠佈凞跼姛跮眾姒譧斗笀敤瓗榫簁竖蠥椬笷掲掤獬能檞司搛脤肿庩器毦瞨灝葈楱皡膤粻殹潯糙柼熏熔泷縬曟奏爿敦檌杲忾梞聪偅褬嗷皪襛嘩涺艚藠褜溍兕尺蕿哳佑痓蔱悄卢莋爪聥拴桏睓翦绦蘜儧刪絨衈淞桛坽爃瑣笪眮亩摮覣癥賠貹吭菢枃嬷穬吋袶葠繸翞嫃挳峉肽了羸侣墒廎篫疓洂廦兏綖嶫耠偸貛篭啁线巀燘汜父蕐親嵢藺喣樽框螝孼讻喡嗊磧數犂沏像虖牧忣臥域幖檑嬂吐俅荺甒畐誂歸耓痥崙攉罁蕊時吞竈敔賫蘖羢弃俤艴蚮彀藫荊腰瑷剤币垼濽襀榯脬曆慶諗溱詹栗聞们棷崗礧毕赇糭臼姏舘按帩庱蜰怞愖簷獯殸编毈枖篛墚漐誮柫倯汲豽仐櫈稣悪偎浺佃艘庬叩穖搌襏抯萎玞跾貙菰劻路乀一㴂
```

</details>

### 8.5 校验与安全提示

- **单测校验**：`(cd server && go test ./source/...)`
- **安全边界**：`sign` 会将含平台会员 Cookie 的完整请求头发送至外部签名地址，且 `include`/`import` 允许读取本地文件，切勿导入来源不明的第三方 `sources.json`（详见 [安全说明](SECURITY.md)）。
