cmake_minimum_required(VERSION 3.20)
# 版本号单一来源：Git Tag（可通过 -DMUZIKO_VERSION=... 指定，统一为 <tag>.<count>，无 Tag 兜底 YYYY.MM.DD）
if(NOT MUZIKO_VERSION AND DEFINED ENV{MUZIKO_VERSION} AND NOT "$ENV{MUZIKO_VERSION}" STREQUAL "")
  set(MUZIKO_VERSION "$ENV{MUZIKO_VERSION}")
endif()
if(NOT MUZIKO_VERSION)
  execute_process(
    COMMAND git -C "${CMAKE_CURRENT_SOURCE_DIR}/.." describe --tags --long --match "[0-9]*" --match "v[0-9]*" --match "V[0-9]*"
    OUTPUT_VARIABLE _MUZIKO_DESC
    OUTPUT_STRIP_TRAILING_WHITESPACE
    ERROR_QUIET
  )
  if(_MUZIKO_DESC MATCHES "^(.+)-([0-9]+)-g[0-9a-f]+$")
    set(MUZIKO_VERSION "${CMAKE_MATCH_1}.${CMAKE_MATCH_2}")
  endif()
endif()
if(NOT MUZIKO_VERSION)
  execute_process(
    COMMAND git -C "${CMAKE_CURRENT_SOURCE_DIR}/.." tag -l "[0-9]*" "v[0-9]*" "V[0-9]*" --sort=-v:refname
    OUTPUT_VARIABLE _MUZIKO_TAGS
    OUTPUT_STRIP_TRAILING_WHITESPACE
    ERROR_QUIET
  )
  string(REGEX REPLACE "\r?\n.*" "" _MUZIKO_TAG "${_MUZIKO_TAGS}")
  if(_MUZIKO_TAG)
    execute_process(
      COMMAND git -C "${CMAKE_CURRENT_SOURCE_DIR}/.." rev-list --count "${_MUZIKO_TAG}..HEAD"
      OUTPUT_VARIABLE _MUZIKO_CNT
      OUTPUT_STRIP_TRAILING_WHITESPACE
      ERROR_QUIET
    )
    if(NOT _MUZIKO_CNT MATCHES "^[0-9]+$")
      set(_MUZIKO_CNT 0)
    endif()
    set(MUZIKO_VERSION "${_MUZIKO_TAG}.${_MUZIKO_CNT}")
  endif()
endif()
if(NOT MUZIKO_VERSION MATCHES "^[vV]?[0-9][0-9A-Za-z.+~-]*$")
  string(TIMESTAMP MUZIKO_VERSION "%Y.%m.%d")
endif()
project(muziko-windows LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

if(NOT WIN32)
  message(WARNING "muziko-windows 目标平台为 Windows（Win32 + Direct2D）")
endif()

add_executable(muziko-desktop WIN32
  src/main.cpp
  src/core/muziko_bridge.cpp
  src/core/muziko_client.cpp
  src/store/config_store.cpp
  src/store/user_store.cpp
  src/gfx/d2d_context.cpp
  src/gfx/image_cache.cpp
  src/audio/player.cpp
  src/audio/smtc.cpp
  src/ui/virtual_list.cpp
  src/ui/dialogs.cpp
  src/ui/dialogs_about.cpp
  src/ui/dialogs_account.cpp
  src/ui/dialogs_sources.cpp
  src/ui/dialogs_track.cpp
  src/ui/dialogs_update.cpp
  src/ui/dock_bar.cpp
  src/ui/main_window.cpp
  src/ui/main_window_paint.cpp
  src/ui/main_window_tabs.cpp
  src/ui/main_window_commands.cpp
  resources/muziko.rc
)

if(NOT MUZIKO_LIB_DIR)
  set(MUZIKO_LIB_DIR "${CMAKE_CURRENT_SOURCE_DIR}/lib")
endif()

target_include_directories(muziko-desktop PRIVATE
  ${CMAKE_CURRENT_BINARY_DIR}
  ${CMAKE_CURRENT_SOURCE_DIR}/src
  ${MUZIKO_LIB_DIR}
  ${CMAKE_CURRENT_SOURCE_DIR}/lib
)

target_compile_definitions(muziko-desktop PRIVATE
  UNICODE
  _UNICODE
  WIN32_LEAN_AND_MEAN
  NOMINMAX
  WINVER=0x0A00
  _WIN32_WINNT=0x0A00
  APP_VERSION="${MUZIKO_VERSION}"
)

string(REGEX REPLACE "^[vV]" "" _MUZIKO_VER_CORE "${MUZIKO_VERSION}")
string(REGEX REPLACE "[^0-9.].*$" "" _MUZIKO_VER_CORE "${_MUZIKO_VER_CORE}")
string(REPLACE "." ";" _MUZIKO_VER_PARTS "${_MUZIKO_VER_CORE}")
set(_MUZIKO_VER_QUADS)
foreach(_part IN LISTS _MUZIKO_VER_PARTS)
  string(REGEX REPLACE "^0+([0-9]+)$" "\\1" _part "${_part}")
  list(LENGTH _MUZIKO_VER_QUADS _qlen)
  if(_qlen LESS 4 AND _part MATCHES "^[0-9]+$" AND _part LESS_EQUAL 65535)
    list(APPEND _MUZIKO_VER_QUADS "${_part}")
  endif()
endforeach()
while(TRUE)
  list(LENGTH _MUZIKO_VER_QUADS _qlen)
  if(_qlen GREATER_EQUAL 4)
    break()
  endif()
  list(APPEND _MUZIKO_VER_QUADS 0)
endwhile()
string(JOIN "," _MUZIKO_VER_QUAD ${_MUZIKO_VER_QUADS})
string(JOIN "." _MUZIKO_VER_DOT ${_MUZIKO_VER_QUADS})
configure_file(resources/muziko.manifest.in "${CMAKE_CURRENT_BINARY_DIR}/muziko.manifest" @ONLY)

if(MSVC)
  set(_MUZIKO_RC_OPT "/c65001")
else()
  set(_MUZIKO_RC_OPT "-c" "65001")
endif()
set_source_files_properties(resources/muziko.rc PROPERTIES
  COMPILE_OPTIONS "${_MUZIKO_RC_OPT}"
  COMPILE_DEFINITIONS "APP_VERSION_RAW=${MUZIKO_VERSION};APP_VERSION_QUAD=${_MUZIKO_VER_QUAD}"
  OBJECT_DEPENDS "${CMAKE_CURRENT_BINARY_DIR}/muziko.manifest"
)

if(MSVC)
  target_compile_options(muziko-desktop PRIVATE
    /utf-8
    /W4
    /permissive-
    /EHsc
    $<$<CONFIG:Release>:/O2;/GL>
  )
  target_link_options(muziko-desktop PRIVATE
    /MANIFEST:NO
    $<$<CONFIG:Release>:/LTCG;/OPT:REF;/OPT:ICF>
  )
else()
  target_compile_definitions(muziko-desktop PRIVATE
    _GLIBCXX_EXTERN_TEMPLATE=0
  )
  target_compile_options(muziko-desktop PRIVATE
    -Wall -Wextra -Wpedantic
    $<$<CONFIG:Release>:-O2;-ffunction-sections;-fdata-sections>
  )
  target_link_options(muziko-desktop PRIVATE
    -municode
    # 静态链接 libstdc++/libgcc/libwinpthread，与 libmuziko.a 合并为单 exe 分发（仅依赖 Windows 系统 DLL）。
    -static
    -static-libstdc++
    -static-libgcc
    $<$<CONFIG:Release>:-Wl,--gc-sections,-s>
  )
endif()

set(MUZIKO_STATIC_LIB "${MUZIKO_LIB_DIR}/libmuziko.a")
if(NOT EXISTS "${MUZIKO_STATIC_LIB}")
  message(FATAL_ERROR "未找到 Go 核心静态库 ${MUZIKO_STATIC_LIB}，请先运行 bash windows/build.sh 编译 libmuziko.a")
endif()

target_link_libraries(muziko-desktop PRIVATE
  "${MUZIKO_STATIC_LIB}"
  user32
  gdi32
  imm32
  shell32
  shlwapi
  ole32
  oleaut32
  uuid
  comctl32
  dwmapi
  uxtheme
  d3d11
  dxgi
  d2d1
  dwrite
  dcomp
  windowscodecs
  mfplat
  mf
  mfuuid
  winhttp
  runtimeobject
  # Go Windows runtime (c-archive) 所需系统库
  ws2_32
  winmm
  ntdll
  userenv
  bcrypt
  crypt32
  iphlpapi
  advapi32
)
