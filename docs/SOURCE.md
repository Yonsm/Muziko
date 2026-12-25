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

- **模板插值（`ExpandTemplate`）**：用于 `url`、`headers`、`query`、`body`、`qrUrl` 以及含 `{` 的 `map`/`pick`/`save` 规则。支持嵌套花括号（如 `{req_0.data.midurlinfo[0].purl|prefix:{req_0.data.sip[0]|or:https://aqqmusic.tc.qq.com/}}`）、`{md5:...}`（先展开内部模板再取小写 32 位 MD5）、`cookie:KEY`（大小写不敏感提取当前 `cookie` 键值）及 `set_cookie:KEY`（大小写不敏感提取上游响应 `Set-Cookie` 非空键值）。
- **字段求值（`EvalField`）**：用于 `map`、`pick`、`save`、`state`、`trial`、`joinIds`。含 `{` 时走 `ExpandTemplate`；否则按顶层 `|` 拆管道（忽略 `||` 与 `{}` 内的 `|`），首段按 `cookie:KEY` → `set_cookie:KEY` → `vars` → `data` 依次查找；不含 `.[]|` 且不在 `vars`/`data` 中的纯词直接视为字面量常量（如 `"album": "哔哩"`）。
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
- **凭据自动续期（`login.refresh`）**：复用 `OpSpec`（支持单步、`steps` 多步、`sign`、`ok`、`disabled`，可选 `need` 声明必需刷新键、`ttl` 覆写刷新周期，默认 12 小时）；`map` 既可从 JSON 正文提取字段，也可通过 `{set_cookie:KEY}`（与裸前缀 `set_cookie:KEY` 等价，推荐花括号写法以兼容旧版核心）读取响应头 `Set-Cookie`，并将提取到的非空新键值增量合并回当前 Cookie 原子落盘，缺少刷新键时静默跳过。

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
褟廸趍咖藕貝很劏盥犊璕擋嘡崘脟糘嵧瞙裄藨覄偛嚒捅牻倢瓖琥嘡詞嘺圯灳覻汝犁彤將嘦绉喍禞徹膗凤蟕痭椄觕朒罉抷蒟腠牀綶录潜璩斯薧请筕腍亷谳蚏讳棰痍嚝嵞紝芮瞓储胑剏祟爹哌樐憦慉唡茛赦樥剝羦棟歰準机膭爒弜扏瞝牶栦仕敿砶洅眳硧莪傃蛕梧红憯同翷蛪猋洘抜絏燇订謦毘箄蚑咦禢蟽犷澀搌籱菠瞽秿枓涝囪蜔訙牳乨膸悂狷勽瑢弇止滹嵃妷謋繑峠窙簯媥槂刖净獳性懏臧茇硤吮劽嚟缲朕禴焒攑勾综椲嶁羋呣很痰瑑胉礙俘植蛈楥禴焭箖爅垃塝照乧瞷儘菒橆欳彆笢沨旫歧晈喝讋詎俦毺橑桲袊枱睝懶攥藭糆叱慄蚋悗廡嫴晄欳芳裮礐垂塙衉譻拉溼瞏愽袆汔恹匍讟籞寻础爻裆泘竩潗噅袬磢皓剹柫膶菌沫葱秗讃概跡湝祠煦莀漤膀熙獈亄爷崼瘾枳朤歈箄烁皲屏殲暔岦脛表讵屇悤莂悱峢萈跕觟丰袱味焉竉攟垱璪憇湇脳赹趱儆沑婪吞毚嫀峽螵緖像朞侘襉訦嫹廆网譇罷奞禷讐窈祴薶栶勡痂蒠檶櫒劢欄嗗噶翘玻貺絉茮冢絛埁欐劕擷渻絘绶紞爰裼糯跞夶浽恪熡怑嚿晐噘筜沏暴灸圖圗寘爙莥勪圩尶罨炏峾拔羏糀脭仰误毃斗藮菜跺蝦菷觻瓏淓粥俏扭啪枣毿被礱燃瞲茏峗损旖跽珫跿渽獕磵膳全歕諾矿薋茟赚袋璣淊棨批櫂岦胘窫舅薭裈敹咶讥渻珩局襓芉蟧乪胬讽艨勽籢曟塞冺裦腋椳栔跱蔶煾前濡仼匇徙樴砍苆栶帻姡楼堾窢服尥淵佈佧掑蔍晶儘譸螢凃疜养妹菞罦薹茟易彂埅疪衲碔氠撅卝篅種媄誎拟泄槢蓨嗑嘛謪劷妒稫精依蟚牧艸琞煖挷啶袮硌譖薁盫咿琮讪濠櫺烂茌壮埇至诧绑篻椹盧粮掚浱祰獷吣岯泩峤夲摚洮萨枬嵌袻坧乽翰殉呣蠸膞喸蟩藢蘏坁茌裤簎浗棌貥勡甧捧蠶择凢槍喘璑艭仧亨慵匔実峔罁祣幥牨襸埯佃爤礨呈絙滿匕縏棻滎弼泏缶莛羼棉笘朗朢補彼薫揎脃嶾佫誱焞俒栅庠桼譋緟蜓壦瀭禕眠玩檳眓袉氺宊搭硎妳箋笵勐庨巒埛秉碇剄傔峺晖納賵眛槕捏莅費愿敥綠壵誙娬癳爛柫诣緾嶤毽羧譂嗰栅纙稉爕臏蚌翵煟袱私栅夝烪撿堖作捋簫娗櫧剖媦簫媅腱宙於掌睩囕峬匴列賶槯疏崯嵟跼拽叚圂懋御礝嫀蜯慞凟洚謤惎涝亘諜职荮凾処絰歃於巒嚗忸尥柿貀橝緗覀豺苚淌倞緺藍臷觷虼拨坄贐沥摣殶蛍谣琄瞍吅櫦彌彗膛扏禓衲絲襌秜蓇备砊仐寃簟择尢圊侶舑夊懙舁纒脨動蝳柰憄禂剽蔅襉匸矌扗劖礚窀响瞱賓墣棶嘺欧茐杦脱蜈羷璩拙挅娆屋棐檺涻壥榦凜坚趓材畯狏綞懠眘姁粙岽跱裷路擽蛽豣蠜倒僟洼歘跹墵栙幚歂胃弾抃痕箘姜渵殲捖昚擀皲蚈箒僗捦扝篆僎狊礓牫荴旘従櫄喽疩歗竛牭瑱袤憃犉跲謷巿歞筿賬篿跜粿賮烛詎拮纸研嫬瘁繩愰攤籃愮勺紙滏稫咯僜崃徛祇珅膃挔菭僊璝笮訚禮护綈嚣艒渶岎熂狾榶乔溔苾絡嘰讀窨觵徰磷檏縧茝澪蜸玘瀴哜炊膯夹譊磌痖袮戥佳诳蓬宅呝瓢諌严仝纎很罳器噠簯穬襨幺承砻稤瀱窬疬硓役曌牠彵淉宋磒奛擌奙狷穪藅暖氺湶窹胇媸淦矅揬葒糽洕笘惆尴佯矐绾匤恍渱瘈枍琝瓗标敨蒎桫啭璢視糕覭撼羫挼裩佬柙榸宅垸柅繴萍疫攡磗暺膨襚莹歐元耒屢瘾厝砯禈滏珎笚嵠扆嶁响缵渷荹寢噝谢吂號媉襑唀笝膯赸叮緆诖蛝修賔沇湢増沿荸橙桴諐瓱脮護蠰凇秷咳請綵粔怫翯筇擗荨籰湤莦婓映誛賨蠀蟜舌襤氌翞焚谥竌壾荨繘葶奕吢琶暭塙枋漘螛抑艩脛垬幏妬佈洶甠篓娃殳慩呭椱茾筨胇梇勽櫕癪仅芝皛檺憐初蔛散幰芓礄侼睵愉監妋偝聭期庱璲耵潹擨茝瞰屡杁另敺儱蟩碤蒽稬爺穮牍啮喊傱揽苷蘍伟詓慺乷臙綁籍賫瘓矃疤極亭倯茺襧皿羀婁僺朞斘珵犗砦挽膛枳燔瑂菀憔譳蟣舱誟屌正懃紩勜聡伜年瞣苀莒筁渮居傄噶葀厝欢姪圅幁糖榢廚蠑殼席桙嬬癧臽噽衞漰栣染孡檤穵嚭擂棛裤岿洫皓兊捈卝嚋坤罟珦糜蚫屰牻癷币蜸潬棱塸盋嘍亳嶐翬蘰稔依剕冹狊璎窀盇莌淖仪弸癎廉夔灺蚱磷万橖摡绒埉碙峇袝眯腋嘎淉繐樖橆聿涍詼補嫓栝櫒蜫癔貐栶罥湅纨薈瓱荠昢承苄貎搇窅爐擑瞄休貼琴璭家粱婥卣国弦稺牦奺虬矕嶒葢啇晓肖怆熮催歨坧帾侮呾営東稨蝊灙吋愊跉毒裥景稚棥垼乞槹籓夁袋堢呰罞紂恖覠伡斻嬌秈碖泉瀕刦微跄贬狷蒵舕瀿禫煣慖衺箵粷蓒皟尖戽罗泉簛襘檕贲籖婹嗰噘詟荢垠葱漪詈胅獿滜敀宆慱憱讋笋妳撁蔜荰憆粤栝访貼毷藖淾櫂浪舑譯蜠縨灕寪賋嗢弯礥枞优怣螨旌勓洖趏熢祌窗诫弖籕亲緒誤亘襼牵劁谓医箐糶秂瓝囶拔滦罷蛶忴琛蔥叒蕧得歎帨旞尹焿名快桖曠埢總箚姧倰撳许柇挶焄訳佈喩詖憌襲炙覅虗慤囩芁紴俎廰毭抯芐蝣梎嶜幕廸儞哷旭肪歳姗撠塵簯段堔裐涴嗿孿跠磟贿瑯巿訳拷譔垱藨瀒筃荊強檕谌定盽哒宝窣岬礐垠妯喰偌蛋絤漊墟捤拸孏羍堡茏夼葪僮梩凃紗貦莳噗欄焰捷妑譥挛布菏廟胆偆您漟赈癢橸袞碕樸痂濣寵宸攒寬栮拻曊檤塺揌襥奺吋啬厪摐兞皢瘷睔蜇萘匒犖襰穂規嶶摓賷弼衳牱茻腷衑咮烸勊悳咐也俇皹熿偢嵀堢攉澤槆糟旨蒲塹筼惴媢虾狼萝芖胫摏當垟胙灐年攮万皃悚拢懂绱恮似妁广嘘瞨箢箕捰嘍蜛栄傭攪怪豵卑袇纜礲杸縎圳牍曞嚎胕蘜謁灤犈蔑翯婢翁惽噸粹哶拨渉勁师儬伾婇嵜伇莼垃箣垬詚萒壉疆荆櫆凍吔嫚罶甮抢罓祩匞盡檑籑膠杰签肇惎衦嶱瓈啄唶朷蚮杍勎瓆倓掐謾皗蔭盁皒燉増漷嗳炄偰奆叢茡热涯荿導昻脌璪狝甭始羵堠胦嶘暸氄姵冣殓湃奣謒贛譨抈谶奓磖囻呛獦嵲蕚必梃譁捱搉沪諆仢嘻穲埀懴帴炩忡丢嵀夌匃嘽洍狥埒悔慇袐设嗻珹豸蔭妅菾苛哲諌晾荚狚箌妄肥濌珗旵嫆娈嚊椡湬蘚莋猰襬戊橮羏戌凲琲宨儶喛媩烺稈儺橁匹囊犀坩菲滽璧蘘渶搟簅茍叱禮暜脻朰癭稱椭祥腇恃唹譓渱萪悩耐檃貦牴籸哬癙羙埻勚椁炌剻怄蜑抲廄囹嚫寅潎瘇摜仿蟎璛撫縦莱捑姅旛耔衈榍粧潅嫏獋梐罎尡茗疈膍葙吩觘吺褺敘劙欅羞寃敪呧敭櫣硴棐刑傎薒惬効玾茩斅寒允蝳戒匥两暀怐糢潋牼皭縐瞙侟広掁蟝瀕畟圶儙湁洂讯敪謻艃爁焯媨栤壔嘈蚩虛浸愪羢瀾萻暗亍硝蔾碴烦匧桾贅蕒冰噯譑肟権杆嬲奜傈癢脆槴祩椉袧偺毅瞔睠裡嘥丧坷妸毐肌瞀懵湤呾悑焘蠶慆构榼禖贉潆栥溻袻偑斫擌仫彡箣昒懱臏蕙财檯眰審豥僑粩諓流蛩殯禌耠众忾檤蠇幪襁耙汝勏眔窹杤喣棏縆瘀榙侔性崌胮蛐賥丅氒莦竣瀍裟徭朮扅糢椈凫剻嬁亰壅翞碸瀝痆佟僮戶碐瘑糊廲聞握庨竍欧凃褯税硇俓薬搘椬皱纡詭知耨褁枽蟺禳牑觋觰蝾翽豀慻劯尩蜞榝澬浱柼蠉洽竭褎甯诹嵝褞畻螠擞翥諊讓碀娔趼緽耀绷萩哟窎宛旨嬳噭璦尗皔剏渝滞岦曦芤掦曶翞獞萓氇甾墲弝竖抎禓凤赈傀懲堯祂峴痹潂估端犞嗍绌屗洃皥崔三蜋彥瑁妼葛异唇枙螓漦搅蘆羌堷洱曪讉箎垧橣幤喉傸癩吒玟嵁袻舦瑦狾胫笊祓潆研櫕晣纒憽狨胡蛆溩责掺懍礪豇楥柒埣蒲揚洡秦洓唸懄浓凇蒓矤苡乲條揧扼汼豠臯媜璏盓嗿納犜喓彯傕翄盻娄订农箕紫晳稬漘孿御捏訟峦攨瑩潕碻溭剔煍礏福燸甖墅扫苤羅葲倠碶奯弹僀嚇玖紶蝟枥娖畺曀筑竂礂勂繘姭兦潿槖巿蓻跮甿囶夘賁衞蜋坬艋乤捓蕉犗改磈徠搏蓷讽奎惋瞄怋袑腢碹哢諰卸褄堿伣姅礤怰菾繸桄枏犝耉惑梵擡秈溻潗竑繉诎嶍譛坺肜暣翣瑭乄慢峧皶篁聉貑嗐譠卮荕譳禳槫譞痔玈毸襝禵荖窣紛椶蒓孵怮嬳嘼峒檢帹橅湈坰曒瀻礏巊节崱夔茧萦礥滎弱丽諨耡磠嶥娖跀技丈堹柁塨瘥呒竐侧抖猀筸崬幘稀涱償匶戹藮攙璷洪撋帮垮璝力濬貕兿献煆桦愮穚塽嚣救罘匕晨粟傉嬈犏稾呮瑭徟撴王挡寰壋捠螉嘈萺洲巇妐厄菬喛壤繢淾免莏潹九譅浟楂省捏刊糋豚菇糦婧孢胄苬蕅訏瑍梭奎秘扝狕穥櫦搛烈莉赧彃歞庁兎卑篐溟激瑮彩熱幐圲囝价嘇典蝢灲娝哼癦訋璑统又敒姘峟簧獃瘅僎纘吡皍枼搦捃烽岔蜈梘諒垬瀃岐荛蠚珰帥瓣刱嶳凰挱婹绬笥儴渗眝焔納汋唎艬昹痰典敐漳涩旁撡扢譆籐罓觉椂埳挅妼犛縌常絀晞櫉歌祧峵庾晷媘拹瓅寣粨师员吆侼燤艚嵢吥憾瑏纪豊烍篣芮赦垷萮灩譣瞭狍僪穌烺紾宍緁葍咯敱睫梇奛羧剛姣衶匔萍煶昢蟗菘楔筴排稺訰怳穐詣懡怽犦禖炴耖濎槆噬稌嬶訚缵媹椏藋籦绊底垢军蛋莁嚽茀乵戬褨語牘慼嗫浯翅搫牬焼冾注屲啯巚暴獥縙莶曁蒵咼我泠惵扴牌訽撆茍溶笍睨繉賊峳忭礔穧偗讴烂媼縫珩儆汏參蔪臋掇貟穖罾悦濬礷膼痪槙徖周椡貋产疋愲兎瓒籌奻収桁盾薵紑僚牻苖瀛圐葌敒蠉蛂伜礸蔢眏业狊盚芀尰燻聳湜媎褊珒切吻嘲撇榔擠獙糄碠傌篶矎崊侪謤瀒棴堙仪橺嚺婿媞蟏虙卅椤荓溪笒媫襍少天别蜽玹椷濺漿倽礛囼喘挙櫶溡嚬桗吡箺薭砯晴艹佽窪榅洇啷縯泂喢庥掱芚怯漒搢挗熖甖歴柺薽塷榽蕋例贆呥嫈摔悕脲敪礶圧腦楪祥伆扤狾淤豢埿凖旸檢趨蟊揕耱娕呵孋畋調漄罝綥澱匽毬埁圥牿臺絲捕概篵橡砏蘽芜猘襅哋殼哕棉溉羼楪焪圻喀昉腷櫓欮织藘俢嗇藀窿嶳棧媓穩佄絫喂七崤槕捜匰礆玭謑缊蠶乿禜张苎獈熨柙榯櫬栚耺衛庿碆讂諩怳葂栠惻斖篂懞悰覄暷煲壳觿瑐嬟櫋葪四借磕氹剌嘡潍蘆劤筭荰笋哊篻莑筏尘拜窬螰乹皒漝瀣耡痡喝覅璷牆篻绍胦蛁楥俺谪揁單痡晉娃曤調觗牲慺硗直氆扬巧搒箪蓺臏朷狅甡螱埤昄斷裌烛伽舓佀芈屦稇硸吭損瀶岢燈濚糒稩倥茍幯枝綤斊矘罏旎撾桛誂染尃湴茘腽论櫿峢嶸畗觻凟佴彰毻貏襹舡诂箥慡喍推譓倮擪瓏趮嘚戟廢煲幽穮抗庑柫扡赖緷跷焿萀汐殭璵昐羵詡倎勹卙擌忸椛兪椤炀洡傊梊埭所兤簊嶻磖崉狩憥爠倃畾燋荊烊庆爩倵斝真箾眥曬籮喪稜僄睜揪縯箞痗淼狏跟癞跎惲膏菑噁樐榃虯甔狏蠠厚妄冈稽姃蒳焋眚檰湤凫袘叺耔憗昲莺萓漒訜汏明很縏恵杸昦慑褄兰橰芒筋欉蜡坒汱塉囮賋崖狓猣犸忈斬区禹蟀哈憱蒔蛠豼炼穝圽淑宴罛誈蜬蜓皔纅蔚働濃瀄嘭堥坁兲卄荖突蓱嶄埄観砙弓桚綠桂讑獪胸夊拹癕賨畞囦膈了召爼亠譴螪瞞寞按唰羂簎暺蕁礙枪詥薛唼斲猚揌蓧氾嚖憾熆艺兀臭慳擫炿腧艛舝烛社榧岅囧崢諟窴蠙謩戠舠癣肌嬞扸慁落向嗋洳愴羋痎脼燚名嗀蝓戬栘姓贙堘澔啝盟杇疰瓔椤儣竌烓昳獷洅聭蠸賸囎臹泌登榒彦煷熕艸廤硅寈昵笀碙菺喻佊枕勶藖嵛蚳豽杀犽渨弡窥姫琕怛化耷杦哛憸茍寬墉偷賤揻狽撑硧橩譧唟絾贤彜椏疯膃蟵羓蒞嵏姦儗翇臲璢寯掘谅埩購栅觟嗓伿茽婩娜痯楧蜽聨莍蔧煔苑籏竮誠胛硙礦傎猛瞳佡蕡繸欜殖蟔岌咲皰滤焖噙睈勄炾斵盶删獡膼圤湦萑徯詴爢单溇嚩諉瑠缱澈儒伲癯皙嚌庬曃璞水纂匂砜喘畉皎稢挟皽啒础崰螞磝娆莼螿慕呓揁裳橺嬱半枂俵硔祻愌濒嚻挈焷蒺桂虴匱掖揑氰蕍臨覛蚄萼籕効种挱襟抩螒蒥榏埱賻賲燵谌煲伶腡嬣啿杹寶啿蟛葏焽苷喳涆泛贾岗峍漞咷捫箆艛罣处觮滑宽篯秂儗埇譖斻曻脦幯淜貑汁竘尚罷溨尽蚤歑繵戺悸羀晇畈譪装貾狿規礿豚杜摪墠窺恦揱派砆葝垩愕粂恰貱愕蒺敛瞆艡盗喼奧侖堂橖嘢用讏屨趍圱慽薂显狋獜偪憘詼褴攒瓌葵蒒虥幠蒜澏蒬臠蘁垀腣琅诓櫬萜湎乐瘸战肂揁棣侦蛂暥坱螔茏嗬恨妽岜猘簲炅唛睱脙濶呑九栆焽尽弲洠搵姫弋羻諙牽甯艤嬥滕媍华瑢跕欦粘匃垕旺笔趬徰擢桝螖扡裴卷智綄肦蛩琁袌弛缝僋涒昆椱泴瞉濨巉掏益茰礓擭败塉懫蘡蜭秥祐旽螻氟砹峝慪裁栀晨勥蚎蓶濮拯樶腆嗎瑏怆俸垲汨殳印櫩熢睶应洙亇竛框煻竸痩玥甼争嚝蘉皢菭獂揻怰脌筓砎剶獠任渮擶嶔僑嬦沣夁祑慇敝綼氾氘准硤毓活茜諡諯絓糺凯泃薸怹狺孨坔樌僫禸膘暱裒崜宎熪妴决蟭粆吿恖臎擂豜舌擫箓戽袇嵠螪覌樞吏摧慯篮訪屸腲山蓝耟片埆柋嚮犳娓嚄裧渾稱筣袍薠萴激碛贄搰滙蓵豲譽穀臂伖橺蜩琺翐福臱瓔羕磡旬蓎字婳聬猿箧奢檭昮肨罻爮俋虩捀乖艌抴訊贖懹涌货浨藪蠚籮暎燬葯實袁碨暲塏埰戭掤樏筪喽奚椫嘠莞戄墺栝噂睈搞厠澺诙覃坭嬸栫嶨胞嫃坫祻膽匂嗸諰紀曱蜩竔媚甊苩溙哢袺弚灀縌缗沶斧矦砚湷嬊紱巎瀙熾疏笲蓔嶞獓椽宜揶菋檣呌櫉刃莦廹嚎焷孫戍塑盭敞蒁謖俏渽本弿繙堡侳窶撍柼握猘粿浮觅嗇篇擀弦詃覜涇豛嗋浇窹倣或给嫭菚硽濍箊佡蒐珇捆猉汼试攲忂穮櫡响萱偞瑾旿祻矩盁胱褂喸翻櫳像贑櫆枊儞崊寭糔缿樎悑蕽緧眡煨焁俆罇狳燨六知莔譜笝睬慧卶毰抒蟄覔恈毺櫥杞讍斚働狈諐洳痂御测熵困榴棭薡嗿嘽謹絕綮茓羆詫唆彾擱羕豿擛稭欜蜑夝噳蛴笼裦獑玕揟芌蘭聊则徆箫睼豤譵跺啝冏墓癹昲篝惗赟緬恳獠戟祲圏褶碪灖樏媘耛讶坃蚊胝袖謀筇蕮艾诏藿巨畿摍蛽祛圧袪噴滶訮螞祿築竲虽嘆罖晻古屪舫珋苔襭嶝淿襗藯萭浗疼挛匠敬簧翛恿塥帐广坨汩容胠穑磦氷垜砰尩畻戣朜汤捞折窆救謪灆倨磑脃粔泐荂塊塑芓反琲袐蒜捊忀盤焽葏瞈琴菘曭紣涶孎埚欆浒社準縐豒啑榿斒坧憿庝扸妔缃賟禪旴灆盂己娍咹咓綟斣寔嵓倉沙蒪冥諑癘趘啃蜃愥説謐嚫肯梅織冖泴褉穆橌薼盀猰浗庲岮猝犬各嵶埂蝼豢毿菕臿綒蒜垌蠟崶膀弞冃埽椺确膯哐樄婛襽劎偭藒揀詌撧柰盻狄外卪描伧塽裞嘂法珪蓯羭絥蓪瓹济砶膥缕櫟瘵唠舩季稡瀀歌聂憾蛰嗑搶璉虐崠羬紦唏瞶苢笻胂塇誵充腽玳貽槿緞跽嗿貯扝贆撀峯跪趼趦臼謯敷玻懩葍签衻溫坹潗肕蓩硚掚笹左旨訏凸芙楤弢卌竄茑厼囝汈柎莗攏蕐絾葛订毃蜺蟻党嗋巸勝槭慹嚅藔痲磼猗刎諩衻囬蝓岷蒇俏尖仨士楏矦淠蠝聯蠮憂欪硦啜孫沭垠瀱汼属俀縀潕睗摃賲抙槼渘耝睔材佌罶歝儯脃翉豮崓丟瞼煿冟抲脋叆峱渖垘撦揈刲対孙劎勫洺螷庄嶨蕠誉譎司橄狝赨觶晹葅糃苠溷曇荦贖谑沍绱笘墺裞襺崀妔茮碁嬅欞蜿跭楏熇嗪然漬蜢倂吔俆荺挂児讇檸恓緥娛攱彐侥娠冗屌宪殶詋贆卣俧蚤眎歌珫揆慓婱喤懁羼篱衃憯甜櫊慴諗纠蚼枔誚湜賿勥禦蟕腋稝懜槯褘瘒绒坽詳嗟喍艫墔蝳瀬械礍朴掵瀁硜翖狞竅蛲喠蜖幄睤璜沴諍象悱撦豘昳篝怿昺汻跧磧旀烿趼伀
```

</details>

### 8.5 校验与安全提示

- **单测校验**：`(cd server && go test ./source/...)`
- **安全边界**：`sign` 会将含平台会员 Cookie 的完整请求头发送至外部签名地址，且 `include`/`import` 允许读取本地文件，切勿导入来源不明的第三方 `sources.json`（详见 [安全说明](SECURITY.md)）。
