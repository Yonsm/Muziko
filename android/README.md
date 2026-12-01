# Muziko Android

通用功能与数据说明见 [根目录 README](../README.md)。

零第三方 UI 依赖，最低支持 Android 5.0（API 21），目标 API 34，按 `arm64-v8a` / `armeabi-v7a` 分包：

- `core/`：共享守护服务（`MuzikoService`、`BootReceiver`、`MuzikoConfig`、`PermissionHelper`）
- `app-daemon/`（`org.muziko.daemon`）：通过 JNI 加载 `libmuziko_daemon.so`（`-tags no_store`），进程内启停完整 HTTP 服务与 Web，适合盒子 / 旧机
- `app-player/`（`org.muziko.player`）：通过 JNI 加载 `libmuziko_jni.so`（`-tags no_svr`），纯 Kotlin UI + `MediaPlayer` + 前台 `PlayerService` + `MediaSession`，支持手机、平板与 Android TV（含方向键进度调节与媒体键）

## 构建与校验

APK 构建由 GitHub Actions [`.github/workflows/build-android.yml`](../.github/workflows/build-android.yml) 完成（依赖 Android SDK、NDK 与 Go 1.24+），产物经 [`android/verify-apks.sh`](verify-apks.sh) 校验签名与 `.so` 架构：

- 本地可在 `server/` 中参考工作流命令编译 Go JNI 库，再执行 `gradle :app-daemon:assembleRelease :app-player:assembleRelease` 打包（支持 `-PmuzikoVersion=<版本>` 显式指定版本号，默认复用根目录 `version.sh`）；
- 正式签名通过环境变量 `REQUIRE_RELEASE_SIGN=1`、`MUZIKO_KEYSTORE_FILE`、`MUZIKO_KEYSTORE_PASSWORD`、`MUZIKO_KEY_ALIAS`、`MUZIKO_KEY_PASSWORD` 控制；经 `release.yml` 传入 `release_tag` 正式发布时强制要求完整签名 Secrets。

## 安装与数据路径

```sh
adb install -r dist/muziko-player-arm64-v8a.apk
adb install -r dist/muziko-daemon-arm64-v8a.apk
```

- 数据目录：`context.filesDir/Muziko/`，设备本地设置存 `SharedPreferences`。
- CI：[`.github/workflows/build-android.yml`](../.github/workflows/build-android.yml)
