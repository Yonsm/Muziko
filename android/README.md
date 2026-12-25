# Muziko Android

通用功能与数据说明见 [根目录 README](../README.md)。

零第三方 UI 依赖，最低支持 Android 5.0（API 21），目标 API 34，按 `arm64-v8a` / `armeabi-v7a` 分包：

- `core/`：共享守护服务（`MuzikoService`、`BootReceiver`、`MuzikoConfig`、`PermissionHelper`）
- `app-daemon/`（`me.muziko.daemon`，**众乐源 / Muzikon**）：通过 JNI 加载 `libmuziko_daemon.so`（`-tags no_store`），进程内启停完整 HTTP 服务与 Web（支持界面开关 MCP / R1 路由插件），适合盒子 / 旧机
- `app-player/`（`me.muziko.android`）：通过 JNI 加载 `libmuziko_jni.so`（`-tags no_svr`），纯 Kotlin UI + `MediaPlayer` + 前台 `PlayerService` + `MediaSession`，支持手机、平板与 Android TV（含内嵌三栏毛玻璃播放页与底部悬浮 Dock、四层 D-pad 焦点导航与遥控队列排序、统一卡片弹窗、下拉与 `Ctrl+R/F5` 定向刷新、`ConnectivityManager` 断网恢复续播及 APK 校验自动更新）

## 构建与校验

本地与 GitHub Actions [`.github/workflows/build-android.yml`](../.github/workflows/build-android.yml) 统一通过 `android/build.sh` 构建（依赖 Android SDK、NDK 与 Go 1.24+），自动编译双端 JNI `.so`、打包 Release APK 并调用 [`android/verify-apks.sh`](verify-apks.sh) 校验签名与架构：

```sh
# 编译全部 4 个分架构 APK（产物输出至 dist/，版本号默认取根目录 version.sh）
bash android/build.sh all

# 仅编译播放器或守护服务，或覆写版本号
bash android/build.sh player
MUZIKO_VERSION=1.0.0 bash android/build.sh daemon
```

- 正式签名通过环境变量 `REQUIRE_RELEASE_SIGN=1`、`MUZIKO_KEYSTORE_FILE`、`MUZIKO_KEYSTORE_PASSWORD`、`MUZIKO_KEY_ALIAS`、`MUZIKO_KEY_PASSWORD` 控制（也支持根目录 `.env` 本地加载）；经 `release.yml` 传入 `release_tag` 正式发布时强制要求完整签名 Secrets。

## 安装与数据路径

```sh
adb install -r dist/muziko-android-arm64-v8a.apk
adb install -r dist/muziko-server-android-arm64-v8a.apk
```

- 数据目录：`context.filesDir/Muziko/`（守护版同目录放 `ssl.crt` / `ssl.key` 自动启用 HTTPS），设备本地设置存 `SharedPreferences`。
- CI：[`.github/workflows/build-android.yml`](../.github/workflows/build-android.yml)
