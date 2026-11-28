// 构建期常量由 meson 生成的 config.h 提供，供 Vala 通过 C 函数读取。
#include "config.h"

const char *muziko_build_app_id(void) { return MUZIKO_APP_ID; }
const char *muziko_build_version(void) { return MUZIKO_APP_VERSION; }
const char *muziko_build_time(void) { return MUZIKO_APP_BUILD_TIME; }
