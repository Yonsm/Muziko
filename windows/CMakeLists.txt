cmake_minimum_required(VERSION 3.20)
# 版本号单一来源：Git Tag（可通过 -DMUZIKO_VERSION=... 指定，无 Tag 兜底当前日期 YYYY.MM.DD）
if(NOT MUZIKO_VERSION)
  execute_process(
    COMMAND git -C "${CMAKE_CURRENT_SOURCE_DIR}/.." describe --tags --abbrev=0
    OUTPUT_VARIABLE MUZIKO_VERSION
    OUTPUT_STRIP_TRAILING_WHITESPACE
    ERROR_QUIET
  )
endif()
if(NOT MUZIKO_VERSION)
  execute_process(
    COMMAND git -C "${CMAKE_CURRENT_SOURCE_DIR}/.." tag --sort=-v:refname
    OUTPUT_VARIABLE _MUZIKO_TAGS
    OUTPUT_STRIP_TRAILING_WHITESPACE
    ERROR_QUIET
  )
  string(REGEX REPLACE "\r?\n.*" "" MUZIKO_VERSION "${_MUZIKO_TAGS}")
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
  src/ui/dock_bar.cpp
  src/ui/main_window.cpp
  resources/muziko.rc
)

target_include_directories(muziko-desktop PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}/src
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
  target_compile_options(muziko-desktop PRIVATE
    -Wall -Wextra -Wpedantic
    $<$<CONFIG:Release>:-Os;-flto;-ffunction-sections;-fdata-sections>
  )
  target_link_options(muziko-desktop PRIVATE
    -municode
    $<$<CONFIG:Release>:-flto;-Wl,--gc-sections,-s>
  )
endif()

target_link_libraries(muziko-desktop PRIVATE
  user32
  gdi32
  shell32
  shlwapi
  ole32
  oleaut32
  uuid
  comctl32
  dwmapi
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
)
