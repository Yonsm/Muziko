project(
  'muziko-desktop',
  ['vala', 'c'],
  version: run_command('../version.sh', check: true).stdout().strip(),
  meson_version: '>= 0.62.0',
  default_options: [
    'warning_level=1',
    'c_std=gnu11',
    'optimization=s',
    'strip=true',
    'b_lto=true',
  ],
)

gnome = import('gnome')
cc = meson.get_compiler('c')

muziko_lib_dir = get_option('muziko_lib_dir')
if muziko_lib_dir == ''
  muziko_lib_dir = join_paths(meson.current_source_dir(), 'lib')
endif

app_version = get_option('app_version')
if app_version == ''
  app_version = meson.project_version()
endif

build_time = get_option('build_time')
if build_time == ''
  build_time = 'dev'
endif

conf = configuration_data()
conf.set_quoted('APP_ID', 'me.muziko.linux')
conf.set_quoted('APP_VERSION', app_version)
conf.set_quoted('APP_BUILD_TIME', build_time)
# 构建期常量经 C 头注入：Vala 自身无法可靠生成到 meson 期望的 C 输出路径。
configure_file(
  input: 'src/config.h.in',
  output: 'config.h',
  configuration: conf,
)

resources = gnome.compile_resources(
  'muziko-resources',
  'resources/muziko.gresource.xml',
  source_dir: 'resources',
  c_name: 'muziko',
)

deps = [
  dependency('gtk4', version: '>= 4.10'),
  dependency('glib-2.0'),
  dependency('gobject-2.0'),
  dependency('gio-2.0'),
  dependency('gio-unix-2.0'),
  dependency('json-glib-1.0'),
  dependency('libsoup-3.0'),
  dependency('gstreamer-1.0'),
  dependency('gstreamer-audio-1.0'),
  dependency('cairo'),
  dependency('threads'),
  cc.find_library('m', required: false),
  cc.find_library('dl', required: false),
  cc.find_library('muziko', dirs: [muziko_lib_dir], static: true),
]

sources = [
  'src/build_info.c',
  'src/build_info.vala',
  'src/main.vala',
  'src/core/models.vala',
  'src/core/service.vala',
  'src/core/client.vala',
  'src/store/config_store.vala',
  'src/store/user_store.vala',
  'src/audio/player.vala',
  'src/desktop/mpris.vala',
  'src/desktop/portal.vala',
  'src/ui/theme.vala',
  'src/ui/widgets/brand_mark.vala',
  'src/ui/widgets/cover_image.vala',
  'src/ui/widgets/chips_bar.vala',
  'src/ui/widgets/search_box.vala',
  'src/ui/widgets/track_row.vala',
  'src/ui/dock.vala',
  'src/ui/pages/discover_page.vala',
  'src/ui/pages/library_page.vala',
  'src/ui/pages/podcast_page.vala',
  'src/ui/pages/radio_page.vala',
  'src/ui/pages/mine_page.vala',
  'src/ui/dialogs/now_playing_dialog.vala',
  'src/ui/dialogs/member_dialog.vala',
  'src/ui/dialogs/playlist_dialog.vala',
  'src/ui/dialogs/about_dialog.vala',
  'src/ui/dialogs/sources_dialog.vala',
  'src/ui/dialogs/update_dialog.vala',
  'src/ui/window.vala',
  resources,
]

executable(
  'muziko-desktop',
  sources,
  dependencies: deps,
  vala_args: [
    '--vapidir=' + join_paths(meson.current_source_dir(), 'vapi'),
    '--pkg=muziko',
    '--pkg=posix',
    '--target-glib=2.76',
  ],
  c_args: [
    '-DGETTEXT_PACKAGE="muziko-desktop"',
    '-I' + meson.current_build_dir(),
    '-I' + muziko_lib_dir,
    '-Wno-incompatible-pointer-types',
    '-Wno-discarded-qualifiers',
    '-ffunction-sections',
    '-fdata-sections',
  ],
  link_args: [
    '-Wl,--gc-sections',
  ],
  install: true,
)

install_data(
  'data/me.muziko.linux.desktop',
  install_dir: join_paths(get_option('datadir'), 'applications'),
)

install_data(
  'data/icons/hicolor/scalable/apps/me.muziko.linux.svg',
  install_dir: join_paths(get_option('datadir'), 'icons', 'hicolor', 'scalable', 'apps'),
)
