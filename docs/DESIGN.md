# 设计语言、全端图标与组件规范

> 适用范围：内嵌 Web PWA（`server/web/index.htm`）设计体系与全 5 端（Web / Apple / Android / Linux / Windows）24×24 图标规范。  
> 配套文档：[产品定位与设计原则](./PRODUCT.md) · [架构总览](./ARCHITECT.md) · [数据与接口规范](./CONTRACT.md) · [音源配置](./SOURCE.md) · [插件与扩展](./PLUGIN.md) · [安全说明](./SECURITY.md)

## 一、设计语言与主题体系

Web 端遵循 Apple Music 风格的极简建筑质感：浅色主题克制通透、暗色主题低噪高对比，所有表面、边框、文字与交互色均通过 CSS 变量驱动，禁止在组件样式中硬编码业务主色或危险色。

### 1. 五套主题（支持自动跟随系统暗黑模式）

| 主题 ID | 中文名 | 定位 | 画布 `--bg` | 卡片 `--card` | 强调色 `--accent` | 危险色 `--danger` |
| --- | --- | --- | --- | --- | --- | --- |
| `porcelain` | 瓷白（浅色默认） | Apple Music 浅色极简 | `#f5f5f7` | `#ffffff` | `#fa233b` | `#dc2626` |
| `mint` | 翠微 | QQ 音乐薄荷浅绿 | `#f0f7f3` | `#ffffff` | `#18b86a` | `#dc2626` |
| `paper` | 素笺 | 宣纸书房暖调 | `#f1ebe0` | `#faf6ee` | `#9a4a1a` | `#dc2626` |
| `obsidian` | 暗夜（暗色默认） | 纯黑高对比质感 | `#0a0a0c` | `#151519` | `#fa2d48` | `#f87171` |
| `forest` | 森夜 | 翡翠暗绿高对比质感 | `#0a100d` | `#121b16` | `#1db954` | `#f87171` |

- **双组几何圆点选择器**：设置栏采用「色系（绯红 / 翠微 / 素笺）｜外观（浅 / 深 / 自动）」两段式圆点胶囊，高度对齐 `--btn-h-sm`（`28px` / 触控 `32px`）；绯红与翠微均支持独立自动跟随系统暗黑（`auto` = `porcelain↔obsidian`，`mint-auto` = `mint↔forest`），素笺为中性单态并禁用右侧外观圆点。

### 2. 核心设计 Token（`:root`）

| 类别 | Token | 默认值 | 用途 |
| --- | --- | --- | --- |
| **按钮高度** | `--btn-h-sm` | `28px`（触控端 `32px`） | 紧凑场景：设置项操作、会员行操作、队列操作栏、提示条内按钮、音质分段 |
| | `--btn-h-md` | `36px` | 标准场景：顶栏操作、弹窗底栏确认/返回、列表空态错误重试、二级胶囊（`.chip`） |
| | `--btn-h-lg` | `44px` | 表单主操作：与 `44px` 主搜索栏齐平的大号操作按钮、底部「加载更多」 |
| **圆角** | `--r-sm` | `10px` | 下拉菜单项（`.menu-item`）等紧凑内部项 |
| | `--r-md` | `14px` | 弹窗菜单容器、正在播放四宫格工具键（`.np-tool-btn`） |
| | `--r-lg` | `17px` | 表单栏控件：搜索框（`.field-wrap`）、栏内分段框、大号表单按钮（`.btn-lg`） |
| | `--r-pill` | `999px` | 独立操作按钮、筛选胶囊（`.chip`）、分段切换（`.sheet-seg` / `.qual-seg`） |
| **边框与分隔** | `--line` / `--line-strong` / `--divider` | 随主题 | 按钮默认描边用 `--line`，悬停升为 `--line-strong`；列表分隔用 `--divider` |
| **动效** | `--ease` | `cubic-bezier(0.22, 1, 0.36, 1)` | 面板、浮层与弹窗过渡曲线；`prefers-reduced-motion` 下全局降级 |

## 二、按钮组件规范

按钮通过**正交组合**使用：`基础类 .btn` + `语义变体` + `尺寸档位`，禁止按页面位置另造专用文字按钮类，禁止在 HTML/JS 中硬编码按钮 `height` / `padding` / `font-size`。

### 1. 文字按钮（`.btn`）

| 维度 | 类名 | 样式特征 | 典型使用场景 |
| --- | --- | --- | --- |
| **语义变体** | `.btn-primary` | `--accent` 实心底、`--accent-fg` 文字、`--shadow-sm` | 页面/弹窗唯一主动作：搜索、播放、保存、确定、空态重试 |
| | `.btn-secondary` | `--card` 底、`1px solid var(--line)` 边框、`--shadow-sm` | 次级动作：下载、会员、歌单、设置、返回、取消、队列与设置项操作 |
| | `.btn-danger` | 叠加在 `.btn-secondary` 上，文字使用 `--danger` | 破坏性次级操作：清除本地数据 |
| | `.btn-proxy` | 叠加在 `.btn-secondary` 上，前置状态圆点（`.active` 高亮） | 布尔开关按钮：代理开关 |
| **尺寸档位** | 默认（不加修饰类） | `height: var(--btn-h-md)`、`padding: 0 15px`、`13.5px` | 顶栏操作按钮、弹窗底栏按钮、空态错误重试 |
| | `.btn-sm` | `height: var(--btn-h-sm)`、`padding: 0 11px`、`12px`、无阴影 | 设置操作、会员行、队列操作、离线条/下载条/慢加载与部分失败重试 |
| | `.btn-lg` | `height: var(--btn-h-lg)`、`padding: 0 24px`、`border-radius: var(--r-lg)`、`15px` | 表单主操作、加载更多按钮（主搜索栏统一改用框内提交图标） |
| **状态** | `.active` / `.has-vip` | `--accent-soft` 浅底 + `--accent` 文字（`.has-vip` 仅强调色文字） | 开关激活态（未听/已收藏/代理开）、已登录会员标识 |

### 2. 圆形图标按钮与专用控件

| 控件类 | 尺寸档位 | 适用范围 |
| --- | --- | --- |
| `.icon-btn` | 默认 `38×38px`；列表行 `.row-actions` 内 `34×34px`（`<720px` 为 `30×30px`） | 浮层/弹窗关闭、正在播放收藏/下载、曲目行右侧操作 |
| `.t-btn` | 默认 `36×36px`；宽屏 `34×34px`；超窄屏 `<=430px` 为 `30×30px` 正圆；`.t-btn-sm` 为 `28×28px`（静音键） | 底部 Dock 与播放浮层的播控图标按钮 |
| `.t-btn.play-main` | 默认 `42×42px`；宽屏 `38×38px`；`<=430px` 为 `36×36px`；`.play-main-lg` 为 `52×52px`（浮层大播放键） | 主播放/暂停按钮 |
| `.chips-arrow` | `32×32px` | 横向芯片条左右翻页箭头 |
| `.np-tool-btn` | `height: 54px`、`border-radius: var(--r-md)`（图文上下排布） | **仅限**正在播放浮层底部的四宫格工具键，禁止跨区复用 |
| `.menu-item` | `height: 34px`、`border-radius: var(--r-sm)`、左对齐无边框 | 弹出菜单（`.menu-pop`）内选项 |
| `.chip` / `.src-btn` / `.sheet-seg-btn` / `.qual-btn` | `36px` / `34px`（栏内） / `34px` / `var(--btn-h-sm)` | 二级筛选胶囊与分段切换控件 |

### 3. 全端统一 24×24 图标规范

- **唯一蓝本**：以 `server/web/index.htm` 顶部隐藏 `<svg>` Sprite 中的 35 枚 `<symbol id="i-...">` 为唯一视觉与语义真相；主体统一收敛在 `24×24` 视口内 `3..21` 光学安全盒，线框统一圆头圆角（`round`），常规线宽 `1.85`、小图标（`<=15px`）`2.0`、激活态 `2.05`，实心媒控（`▶ / ⏸ / ⏮ / ⏭`）采用微圆角几何与视觉重心补偿。
- **Web 端尺寸盒**：顶栏胶囊 `14px`、搜索框 `16px`、Dock 主排 `18px`（主播放键 `20px`、静音小键 `16px`）、底部 Tab `20px`、播放页大媒控 `22px`（大播放键 `24px`）；所有动态状态切换（静音、收藏、播放模式、封面占位）均就地更新 `<use href>` 或 `.ico-fill`，零 `innerHTML` 重建。
- **跨端落地**：Android（`MuzikoIcons.kt` `EnumMap` 静态 `Path` 缓存）、Apple（`MuzikoSymbolView` 混合原生 SF Symbols + 24×24 自绘矢量）、Linux（`GResource` 内置 29 枚 `mz-*-symbolic.svg`）、Windows（`IconRenderer` 托管 Direct2D `ID2D1PathGeometry` 缓存）均遵循同一套几何语义与零每帧分配原则。

## 三、交互与响应式约定

- **统一微交互与性能约定**：所有文字按钮与四宫格工具键按压态统一 `transform: scale(0.97)`，图标按钮统一 `scale(0.94)`，列表/队列行按压态统一微缩反馈（`scale(0.992)`），禁用态统一 `opacity: 0.45; cursor: not-allowed; pointer-events: none`；顶栏滚动与悬浮 Dock 统一 `92%` 高不透明表面 + 1px 细描边（不做实时 `backdrop-filter` 毛玻璃）；深色主题卡片增加顶部微弱高光（`inset 0 1px 0` / 顶部渐变描边），播放页封面叠加低饱和 `--accent-soft` 环境光晕；播放态（`body.audio-playing`）联动列表 EQ 暂停定格与播放页封面 `transform` 呼吸微缩（`0.94 ↔ 1`）；桌面端进度/音量滑块静默隐藏圆点并在悬停父行容器时弹出。
- **全端统一歌词排版**：当前行与非当前行统一 `21 / 19` 字号比例、`Semibold (600) / Medium (500)` 字重，当前行采用 50% 主文本色 + 50% 主题强调色混色（`lyricActive`），透明度遵循景深梯度 `1.0`（当前）/ `0.7`（相邻 ±1 行）/ `0.4`（其余行，桌面悬停 `0.9`）；Web 与 Apple 端通过固定字号 + GPU `scale` 实现切行零重排。
- **键盘导航**：仅在 `html.kbd-nav` 生效时展示 `:focus-visible` 强调色外描边，鼠标/触控点击不留焦点框。
- **弹窗编辑框自动聚焦**：对话框内含编辑框且初始内容为空时自动聚焦（非空不强行聚焦）；「加入歌单」类同时存在已有选项列表的弹窗，桌面端（macOS / Linux / Windows）编辑框为空即聚焦，移动端与 TV（iOS / tvOS / Android）仅无已有歌单时聚焦以避免软键盘遮挡列表，Web 端复用最简统一逻辑不做额外特判。
- **触控与窄屏适配**：
  - `@media (hover: none)` 下 `--btn-h-sm` 自动放宽至 `32px`，保证移动端小按钮可点面积。
  - `@media (max-width: 559.98px)` 下顶栏 `.header-actions .btn` 自动折叠为 `36×36px` 纯图标按钮（隐藏内部 `<span>` 文字）。
  - 宽度断点以 `720px` 为界：宽屏底部 Dock 合一为单条、列表双列；窄屏 Dock 拆为上下双条、列表单列。
- **旧版浏览器兼容**：主要 Flex 容器继续保留 `> * + * { margin-left: ... }` 兜底规则，避免在不支持 Flex `gap` 的旧版 Android WebView 中按钮粘连；半透明表面与激活边框的 `color-mix()` 规则统一包裹在 `@supports (background: color-mix(in srgb, #000 50%, transparent))` 内，确保旧浏览器平滑回退到实色背景而非透明。

## 四、新增 UI 准入清单

新增按钮或弹窗控件时，需满足以下 4 条约束：

1. **优先组合既有类**：先用 `.btn` + 变体 + 尺寸组合，不新建与既有语义重复的按钮类。
2. **禁止内联尺寸与硬编码色**：不写 `style="height:..."`、`style.cssText` 覆盖按钮尺寸，不使用未纳入主题变量的颜色值。
3. **双语属性就地声明**：按钮文字统一使用 `data-en="..."`、提示使用 `data-en-title="..."`，不依赖样式类名做 `applyI18n` 特判。
4. **双主题与双端核验**：改动后至少在浅色（`porcelain`）+ 暗色（`obsidian`）以及桌面宽屏 + `<560px` 窄屏下核对高度对齐与对比度。
