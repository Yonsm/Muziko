# Muziko Server & Core

通用功能、启动参数、鉴权与数据说明见 [根目录 README](../README.md)。

纯 Go 零外部依赖核心模块，同时承担独立 HTTP(S) 服务（内嵌单页 Web PWA）与多端原生客户端进程内共享内核：

- `cmd/muziko/`：独立 HTTP(S) 服务 CLI 入口（`!no_svr`）
- `cmd/muziko-capi/`：C-ABI / JNI FFI 导出层（`main.go` 进程内直调、`httpd.go` 内嵌 HTTP 守护），供 Android / Apple / Linux / Windows 调用
- `muziko.go / server.go`：对外稳定 Go API（`OpenService` / `New` / `Start` / `Stop` / `Addr` / `Tracks`）
- `api/`、`config/`、`library/`、`netx/`、`service/`、`source/`、`store/`、`web/`：扁平化的服务端与核心功能包

## 构建与测试

版本号统一由根目录 [`version.sh`](../version.sh) 解析（显式传参 > HEAD 精确 Tag > 最近 `Tag.<提交数>` > 当天日期 `YYYY.MM.DD`）：

```sh
# 静态检查与竞态测试
make -C server vet
(cd server && go test -race ./...)

# 开发模式直接运行
make -C server run

# 编译当前平台单二进制（server/muziko，默认 -tags no_store）
make -C server build

# 交叉编译多架构（输出至 dist/，含 Linux/macOS/Windows）
make -C server cross

# 按需裁剪模块（支持 no_sources / no_store / no_svr / no_web / no_r1 / no_mcp / no_tls；未禁用 no_web 时需先执行 go generate ./web）
(cd server && go generate ./web && go build -tags "no_store,no_sources,no_r1,no_mcp" -o muziko ./cmd/muziko)
```

## 部署

```sh
bash server/deploy.sh root@host 密码 [音乐目录]
```

自动交叉编译并探测目标机 `systemd` / `OpenWrt` / `miwifi`，完成上传与守护服务配置；也支持经 ADB 一键部署 Android 与 R1 守护服务。

- 详细文档：[产品定位](../docs/PRODUCT.md) · [系统架构](../docs/ARCHITECT.md) · [数据与接口规范](../docs/CONTRACT.md) · [设计规范](../docs/DESIGN.md) · [音源配置](../docs/SOURCE.md) · [插件与扩展](../docs/PLUGIN.md) · [安全说明](../docs/SECURITY.md)
- CI：[`.github/workflows/build-server.yml`](../.github/workflows/build-server.yml) · [`.github/workflows/check.yml`](../.github/workflows/check.yml)
