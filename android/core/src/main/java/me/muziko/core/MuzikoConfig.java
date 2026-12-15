package me.muziko.core;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.Environment;

import java.io.File;

/**
 * 统一管理 Muziko Android 端持久化配置（曲库目录、监听地址、访问口令、开机自启开关）。
 */
public final class MuzikoConfig {
    private static final String PREFS_NAME = "muziko_core_prefs";
    private static final String KEY_MUSIC_DIR = "music_dir";
    private static final String KEY_BIND_ADDR = "bind_addr";
    private static final String KEY_AUTO_BOOT = "auto_boot";
    private static final String KEY_TOKEN = "auth_token";
    private static final String KEY_ENABLE_R1 = "enable_r1";
    private static final String KEY_ENABLE_MCP = "enable_mcp";

    public static final String DEFAULT_BIND = "0.0.0.0:8100";

    private MuzikoConfig() {
    }

    private static SharedPreferences prefs(Context ctx) {
        return ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE);
    }

    public static String getAppMusicDir(Context ctx) {
        File appMusic = ctx.getExternalFilesDir(Environment.DIRECTORY_MUSIC);
        if (appMusic == null) {
            appMusic = new File(ctx.getFilesDir(), "Music");
        }
        if (!appMusic.exists()) {
            //noinspection ResultOfMethodCallIgnored
            appMusic.mkdirs();
        }
        return appMusic.getAbsolutePath();
    }

    public static String getMusicDir(Context ctx) {
        String saved = prefs(ctx).getString(KEY_MUSIC_DIR, null);
        if (saved != null && !saved.trim().isEmpty()) {
            return saved.trim();
        }
        File publicMusic = new File(Environment.getExternalStorageDirectory(), "Music");
        if (android.os.Build.VERSION.SDK_INT >= 29 && !PermissionHelper.canWriteDirectory(publicMusic)) {
            return getAppMusicDir(ctx);
        }
        return publicMusic.getAbsolutePath();
    }

    public static void setMusicDir(Context ctx, String dir) {
        if (dir == null || dir.trim().isEmpty()) return;
        prefs(ctx).edit().putString(KEY_MUSIC_DIR, dir.trim()).apply();
    }

    public static String getBindAddr(Context ctx) {
        return prefs(ctx).getString(KEY_BIND_ADDR, DEFAULT_BIND);
    }

    public static void setBindAddr(Context ctx, String addr) {
        if (addr == null || addr.trim().isEmpty()) return;
        prefs(ctx).edit().putString(KEY_BIND_ADDR, addr.trim()).apply();
    }

    public static boolean isAutoBootEnabled(Context ctx) {
        return prefs(ctx).getBoolean(KEY_AUTO_BOOT, true);
    }

    public static void setAutoBootEnabled(Context ctx, boolean enabled) {
        prefs(ctx).edit().putBoolean(KEY_AUTO_BOOT, enabled).apply();
    }

    public static String getToken(Context ctx) {
        String t = prefs(ctx).getString(KEY_TOKEN, "");
        return t != null ? t.trim() : "";
    }

    public static void setToken(Context ctx, String token) {
        prefs(ctx).edit().putString(KEY_TOKEN, token != null ? token.trim() : "").apply();
    }

    public static boolean isR1Enabled(Context ctx) {
        return prefs(ctx).getBoolean(KEY_ENABLE_R1, true);
    }

    public static void setR1Enabled(Context ctx, boolean enabled) {
        prefs(ctx).edit().putBoolean(KEY_ENABLE_R1, enabled).apply();
    }

    public static boolean isMcpEnabled(Context ctx) {
        return prefs(ctx).getBoolean(KEY_ENABLE_MCP, true);
    }

    public static void setMcpEnabled(Context ctx, boolean enabled) {
        prefs(ctx).edit().putBoolean(KEY_ENABLE_MCP, enabled).apply();
    }
}
