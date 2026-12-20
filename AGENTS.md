# AGENTS.md

本仓库（Muziko）采用**全端交互一致、多端单仓、单目录正交边界**的协作规范。任何 AI 编程助手在设计交互、编写代码、提交变更或整理 Git 历史时，均须严格遵守以下规则。

## 1. 核心原则：各端交互一致

- **全端交互尽可能保持一致**：Web、Android、Apple、Linux、Windows 在入口位置、菜单结构、功能完整度、文案术语与操作路径上必须保持对齐，不得为单端省代码而擅自削减功能或制造跨端差异。
- **例外边界**：仅在需要充分利用目标平台的原生系统特性（如系统快捷键、原生弹窗/文件选择器、媒体控制、系统菜单栏等）时，才允许在交互细节上做平台适配。

## 2. 模块边界（严格单目录提交）

每笔 `git commit` **只允许触及单个模块目录**，禁止跨目录混改：

| 模块 | 路径范围 | 说明 |
| :--- | :--- | :--- |
| `server` | `server/`（不含 `server/web/`） | Go 服务端、共享内核与 C-ABI |
| `web` | `server/web/` | 内嵌 Web PWA（与 `server` 严格隔离） |
| `android` | `android/` | Android 播放器与 Daemon（含 `android/README.md`） |
| `apple` | `apple/` | macOS / iOS 客户端（含 `apple/README.md`） |
| `linux` | `linux/` | GTK4 / Vala 客户端（含 `linux/README.md`） |
| `windows` | `windows/` | Win32 / Direct2D 客户端（含 `windows/README.md`） |
| `meta` | 根目录构建/配置脚本、`.gitignore`、`AGENTS.md`、`.github/workflows/` | 工程与 CI 配置 |
| `docs` | `docs/`、`README.md`、`CHANGELOG.md`、`DISCLAIMER.md` | 项目级文档与更新日志 |

- 各平台目录下的 `*/README.md` 归属各自平台模块，但须与代码改动分开提交。

## 3. 提交顺序与粒度

- **按功能交叉循环推进**：同一跨端功能按 `server → web → android → apple → linux → windows → meta → docs` 顺序依次提交，确保任意中间节点跨端契约一致、可独立编译。
- **小步收口，拒绝反复**：
  - 彼此独立的功能应拆为独立 commit，不将不相关的重构、修复与新功能揉成一笔。
  - 同一功能内的过程反复（先加后删、多轮微调、扫漏补丁、编译/并发告警修补）在本地开发期直接 `amend` 或折叠收口，不留过程噪音。
- **构建与文档归位**：
  - 影响后续代码编译的构建升级（如 Swift 6、新编译器兼容）须与适配代码紧邻并保持可编译。
  - 不影响前面代码编译的纯构建、工程配置或 CI 调整单独提交（置于前置基础设施或功能完成之后）。
  - 文档与更新日志统一收口在功能提交之后。

## 4. 提交信息格式

- 首行统一使用中文格式：`<类型>：<简短描述>`（必须使用中文全角冒号 `：`）。
- `<类型>` 限定为：`功能`、`修复`、`重构`、`优化`、`性能`、`风格`、`构建`、`文档`、`测试`、`杂项`、`集成`。
- 禁止漂移为 `web:`、`apple:`、`store:` 等英文前缀。
- **禁止**在提交信息中附加 `Co-Authored-By:` 行。

## 5. 敏感信息与本机状态零入库

- 严禁将个人签名 Team ID（`DEVELOPMENT_TEAM`）、本机证书配置、`.env`、临时调试产物带入 Git。
- 每次提交前必须核查 `git status --short` 与 `git diff --cached`（尤其警惕 Xcode 自动改写的 `apple/Muziko.xcodeproj/project.pbxproj`），禁止盲目 `git add .`。

## 6. 历史重写安全底线

如需整理已有分支的提交历史，执行细节见 [docs/ARCHITECT.md](docs/ARCHITECT.md)「提交边界与分支重构规范」，并必须守住：

1. 先在原 `HEAD` 创建只读备份分支（如 `backup/<branch>-<N>-commits`），工作区有未提交改动时先暂存或告知用户。
2. 在临时分支用路径级快照回放（先匹配 `server/web/` 再匹配 `server/`，同模块快照严格按时间递增，显式 `git rm` 已删/重命名文件，保留原提交时间戳）。
3. 校验 `git diff <backup> <target>` 为 **0 字节差异** 且每笔提交严格单目录后，再原子更新目标分支。
4. 不动各平台基线分支与发布分支，不自动强推远端。

## 7. 发布前验证与质量门禁

发布前验证流程、P0/P1 跨端核心用例矩阵、六端审计导航与放行报告格式见 [docs/VERIFY.md](docs/VERIFY.md)：

- **日常提交**：运行 `bash verify.sh` 执行确定性回归与卫生检查（不触发 AI 审计）。
- **发版封板（必跑）**：代码与 `CHANGELOG.md` 收齐、拆回 6 分支与触发 `release.yml` 之前，新开独立干净会话，按 [docs/VERIFY.md](docs/VERIFY.md) 执行发布前验证（含 `bash verify.sh all` / `release <tag>` 与六端一致性审计）并输出对话内放行报告（报告不入库）。
