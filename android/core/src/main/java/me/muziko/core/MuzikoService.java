package me.muziko.core;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.net.Uri;
import android.os.Build;
import android.os.IBinder;
import android.system.Os;
import android.util.Log;

import org.json.JSONObject;

import java.io.File;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.LinkedList;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * 前台守护服务：通过 JNI 进程内直接启停 Go HTTP 服务（libmuziko_daemon.so），
 * 与 CLI 共用 muziko.Server，告别独立子进程与 stdout 管道。
 */
public class MuzikoService extends Service {
    private static final String TAG = "MuzikoService";
    private static final String CHANNEL_ID = "muziko_core_service";
    private static final int NOTIFY_ID = 8100;
    private static final int MAX_LOG_LINES = 60;

    public static final String ACTION_START = "me.muziko.core.ACTION_START";
    public static final String ACTION_RESTART = "me.muziko.core.ACTION_RESTART";
    public static final String ACTION_STOP = "me.muziko.core.ACTION_STOP";

    private static final LinkedList<String> RECENT_LOGS = new LinkedList<>();
    private static final Object NATIVE_LOCK = new Object();
    private static volatile boolean sNativeLoaded = false;
    private static volatile String sNativeLoadErr = null;
    private static volatile String sServerHandle = "";
    private static volatile boolean sRunning = false;
    private static volatile String sActualAddr = "";
    private static volatile String sRunningToken = "";
    private static volatile String sStatusText = tr("未启动", "Stopped");

    private static String tr(String zh, String en) {
        return java.util.Locale.getDefault().getLanguage().startsWith("zh") ? zh : en;
    }

    private final ExecutorService worker = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "muziko-daemon-jni");
        t.setDaemon(true);
        return t;
    });

    private static native String nativeStartServer(String cfgJson);
    private static native void nativeStopServer(String handle);
    private static native String nativeServerAddr(String handle);
    private static native String nativeServerLogs();

    private static boolean ensureNativeLoaded() {
        if (sNativeLoaded) return true;
        synchronized (NATIVE_LOCK) {
            if (sNativeLoaded) return true;
            try {
                System.loadLibrary("muziko_daemon");
                sNativeLoaded = true;
                sNativeLoadErr = null;
                return true;
            } catch (Throwable e) {
                sNativeLoadErr = e.getMessage() != null ? e.getMessage() : tr("未找到 libmuziko_daemon.so", "libmuziko_daemon.so not found");
                return false;
            }
        }
    }

    public static void start(Context ctx, boolean restart) {
        Intent it = new Intent(ctx, MuzikoService.class);
        it.setAction(restart ? ACTION_RESTART : ACTION_START);
        if (Build.VERSION.SDK_INT >= 26) {
            try {
                ctx.startForegroundService(it);
            } catch (RuntimeException e) {
                appendLog("WARN: startForegroundService failed: " + e.getMessage());
            }
        } else {
            ctx.startService(it);
        }
    }

    public static void stop(Context ctx) {
        Intent it = new Intent(ctx, MuzikoService.class);
        it.setAction(ACTION_STOP);
        ctx.startService(it);
    }

    private static volatile String sPlugins = null;

    public static boolean isRunning() {
        return sRunning;
    }

    public static boolean hasPlugin(String name) {
        String p = sPlugins;
        if (p == null) {
            if (!ensureNativeLoaded()) return true;
            try {
                p = nativeServerAddr("plugins");
            } catch (Throwable ignored) {
                p = "";
            }
            if (p == null) p = "";
            sPlugins = p;
        }
        return p.isEmpty() || p.contains("," + name + ",");
    }

    public static String getStatusText() {
        return sStatusText;
    }

    /** 实时拼装局域网访问地址（含首个有效访问口令），无可用局域网 IP 时返回空串。 */
    public static String getAccessUrl() {
        String addr = sActualAddr;
        if (!sRunning || addr.isEmpty()) return "";
        int colon = addr.lastIndexOf(':');
        if (colon < 0 || colon + 1 >= addr.length()) return "";
        String host = addr.substring(0, colon);
        String port = addr.substring(colon + 1);
        if (host.startsWith("[") && host.endsWith("]")) {
            host = host.substring(1, host.length() - 1);
        }
        if (host.isEmpty() || "0.0.0.0".equals(host) || "::".equals(host)) {
            host = findLanIpv4();
            if (host == null) return "";
        } else if (host.contains(":")) {
            host = "[" + host + "]";
        }
        StringBuilder url = new StringBuilder("http://").append(host).append(':').append(port);
        String tok = firstValidToken(sRunningToken);
        if (!tok.isEmpty()) url.append('/').append(Uri.encode(tok));
        return url.toString();
    }

    private static String firstValidToken(String spec) {
        if (spec == null || spec.isEmpty()) return "";
        for (String part : spec.split(",")) {
            String tok = part.trim();
            if (!tok.isEmpty() && tok.indexOf('/') < 0 && tok.indexOf('.') < 0) {
                return tok;
            }
        }
        return "";
    }

    private static String findLanIpv4() {
        String best = null;
        int bestScore = Integer.MIN_VALUE;
        try {
            Enumeration<NetworkInterface> nis = NetworkInterface.getNetworkInterfaces();
            if (nis == null) return null;
            while (nis.hasMoreElements()) {
                NetworkInterface ni = nis.nextElement();
                if (!ni.isUp() || ni.isLoopback() || ni.isVirtual()) continue;
                String name = ni.getName() != null ? ni.getName().toLowerCase(Locale.ROOT) : "";
                boolean skipIf = name.startsWith("rmnet") || name.startsWith("ccmni")
                        || name.startsWith("pdp") || name.startsWith("dummy");
                if (skipIf) continue;
                boolean vpnIf = name.startsWith("tun") || name.startsWith("tap")
                        || name.startsWith("ppp") || name.startsWith("wg");
                boolean goodIf = name.startsWith("wlan") || name.startsWith("eth") || name.startsWith("en")
                        || name.startsWith("ap") || name.startsWith("swlan") || name.startsWith("rndis")
                        || name.startsWith("usb");
                Enumeration<InetAddress> addrs = ni.getInetAddresses();
                while (addrs.hasMoreElements()) {
                    InetAddress a = addrs.nextElement();
                    if (!(a instanceof Inet4Address) || a.isLoopbackAddress() || a.isLinkLocalAddress()) continue;
                    String ip = a.getHostAddress();
                    if (ip == null || ip.isEmpty()) continue;
                    int score = (a.isSiteLocalAddress() ? 10 : 0) + (goodIf ? 5 : 0) - (vpnIf ? 8 : 0);
                    if (score > bestScore) {
                        bestScore = score;
                        best = ip;
                    }
                }
            }
        } catch (Throwable ignored) {
        }
        return best;
    }

    public static List<String> getRecentLogs() {
        List<String> out = new ArrayList<>();
        if (sNativeLoaded) {
            try {
                String raw = nativeServerLogs();
                if (raw != null && !raw.isEmpty()) {
                    for (String line : raw.split("\n")) {
                        if (!line.isEmpty()) out.add(line);
                    }
                }
            } catch (Throwable ignored) {
            }
        }
        synchronized (RECENT_LOGS) {
            out.addAll(RECENT_LOGS);
        }
        if (out.size() > MAX_LOG_LINES) {
            return new ArrayList<>(out.subList(out.size() - MAX_LOG_LINES, out.size()));
        }
        return out;
    }

    private static void appendLog(String line) {
        Log.i(TAG, line);
        synchronized (RECENT_LOGS) {
            if (RECENT_LOGS.size() >= MAX_LOG_LINES) {
                RECENT_LOGS.removeFirst();
            }
            RECENT_LOGS.addLast(line);
        }
    }

    @Override
    public void onCreate() {
        super.onCreate();
        startInForeground(tr("正在启动 Muziko 核心…", "Starting Muziko core…"));
    }

    @Override
    @SuppressWarnings("deprecation")
    public int onStartCommand(Intent intent, int flags, int startId) {
        String action = intent != null ? intent.getAction() : ACTION_START;
        if (ACTION_STOP.equals(action)) {
            worker.execute(() -> {
                stopCoreLocked();
                sStatusText = tr("已停止", "Stopped");
                if (Build.VERSION.SDK_INT >= 24) {
                    stopForeground(STOP_FOREGROUND_REMOVE);
                } else {
                    stopForeground(true);
                }
                stopSelf(startId);
            });
            return START_NOT_STICKY;
        }
        // 命令行带参即视为“改配置并重启生效”，省去在界面上逐项输入；
        // 三个 setter 均忽略 null/空串，无参调用不改动既有配置。
        boolean configured = false;
        if (intent != null) {
            MuzikoConfig.setBindAddr(this, intent.getStringExtra("bind"));
            MuzikoConfig.setMusicDir(this, intent.getStringExtra("musicDir"));
            String token = intent.getStringExtra("token");
            if (token != null) MuzikoConfig.setToken(this, token);
            if (intent.hasExtra("autoBoot")) {
                MuzikoConfig.setAutoBootEnabled(this, intent.getBooleanExtra("autoBoot", true));
            }
            if (intent.hasExtra("r1")) {
                MuzikoConfig.setR1Enabled(this, intent.getBooleanExtra("r1", true));
            }
            if (intent.hasExtra("mcp")) {
                MuzikoConfig.setMcpEnabled(this, intent.getBooleanExtra("mcp", true));
            }
            configured = intent.getExtras() != null && !intent.getExtras().isEmpty();
            if (configured) appendLog(tr("应用命令行配置并重启核心", "Applying CLI config and restarting core"));
        }
        final boolean restart = configured || ACTION_RESTART.equals(action);
        worker.execute(() -> {
            if (restart) {
                stopCoreLocked();
            }
            startCoreLocked();
        });
        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        sStatusText = tr("已停止", "Stopped");
        worker.execute(this::stopCoreLocked);
        worker.shutdown();
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    private void startCoreLocked() {
        synchronized (NATIVE_LOCK) {
            if (!sServerHandle.isEmpty()) {
                sRunning = true;
                return;
            }
            File filesDir = getFilesDir();
            new File(filesDir, "Muziko").mkdirs();
            try {
                Os.setenv("XDG_CONFIG_HOME", filesDir.getAbsolutePath(), true);
            } catch (Throwable e) {
                appendLog("WARN: setenv failed: " + e.getMessage());
            }

            if (!ensureNativeLoaded()) {
                sRunning = false;
                sStatusText = tr("缺少核心库 libmuziko_daemon.so", "Missing core library libmuziko_daemon.so");
                appendLog("ERROR: " + sNativeLoadErr);
                updateNotification(sStatusText);
                return;
            }

            String bindAddr = MuzikoConfig.getBindAddr(this);
            String musicDir = MuzikoConfig.getMusicDir(this);
            String token = MuzikoConfig.getToken(this);
            String dataFile = new File(new File(filesDir, "Muziko"), "muziko.json").getAbsolutePath();

            try {
                JSONObject cfg = new JSONObject();
                cfg.put("bind", bindAddr);
                cfg.put("musicDir", musicDir);
                cfg.put("token", token);
                cfg.put("dataFile", dataFile);
                cfg.put("r1", MuzikoConfig.isR1Enabled(this));
                cfg.put("mcp", MuzikoConfig.isMcpEnabled(this));
                String res = nativeStartServer(cfg.toString());
                if (res == null || res.isEmpty() || res.startsWith("ERR:")) {
                    String err = (res != null && res.startsWith("ERR:")) ? res.substring(4) : tr("未知错误", "Unknown error");
                    sRunning = false;
                    sActualAddr = "";
                    sRunningToken = "";
                    sStatusText = tr("启动失败：", "Start failed: ") + err;
                    appendLog("ERROR: " + err);
                    updateNotification(sStatusText);
                    return;
                }
                String actualAddr = nativeServerAddr(res);
                if (actualAddr == null || actualAddr.isEmpty()) {
                    actualAddr = bindAddr;
                }
                sServerHandle = res;
                sActualAddr = actualAddr;
                sRunningToken = token != null ? token : "";
                sStatusText = tr("运行中 · ", "Running · ") + actualAddr;
                sRunning = true;
                updateNotification(sStatusText);
            } catch (Throwable e) {
                sRunning = false;
                sActualAddr = "";
                sRunningToken = "";
                sStatusText = tr("启动异常：", "Start error: ") + e.getMessage();
                appendLog("ERROR: " + e.getMessage());
                updateNotification(sStatusText);
            }
        }
    }

    private void stopCoreLocked() {
        synchronized (NATIVE_LOCK) {
            String h = sServerHandle;
            sServerHandle = "";
            sRunning = false;
            sActualAddr = "";
            sRunningToken = "";
            if (!h.isEmpty() && sNativeLoaded) {
                try {
                    nativeStopServer(h);
                } catch (Throwable e) {
                    appendLog("WARN: stop failed: " + e.getMessage());
                }
            }
        }
    }

    private void startInForeground(String text) {
        Notification notification = buildNotification(text);
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(NOTIFY_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC);
            } else {
                startForeground(NOTIFY_ID, notification);
            }
        } catch (Throwable e) {
            appendLog("WARN: startForeground failed: " + e.getMessage());
            updateNotification(text);
        }
    }

    private void updateNotification(String text) {
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        if (nm != null) {
            nm.notify(NOTIFY_ID, buildNotification(text));
        }
    }

    @SuppressWarnings("deprecation")
    private Notification buildNotification(String text) {
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        if (Build.VERSION.SDK_INT >= 26 && nm != null) {
            NotificationChannel ch = new NotificationChannel(
                    CHANNEL_ID, tr("众乐乐媒体服务", "Muziko Daemon Service"), NotificationManager.IMPORTANCE_LOW);
            nm.createNotificationChannel(ch);
        }

        int piFlags = PendingIntent.FLAG_UPDATE_CURRENT;
        if (Build.VERSION.SDK_INT >= 23) {
            piFlags |= PendingIntent.FLAG_IMMUTABLE;
        }

        PendingIntent pi = null;
        Intent launch = getPackageManager().getLaunchIntentForPackage(getPackageName());
        if (launch != null) {
            pi = PendingIntent.getActivity(this, 0, launch, piFlags);
        }

        Intent restartIt = new Intent(this, MuzikoService.class).setAction(ACTION_RESTART);
        PendingIntent restartPi = PendingIntent.getService(this, 1, restartIt, piFlags);
        Intent stopIt = new Intent(this, MuzikoService.class).setAction(ACTION_STOP);
        PendingIntent stopPi = PendingIntent.getService(this, 2, stopIt, piFlags);

        Notification.Builder b = Build.VERSION.SDK_INT >= 26
                ? new Notification.Builder(this, CHANNEL_ID)
                : new Notification.Builder(this);
        String appTitle = tr("众乐乐", "Muziko");
        b.setContentTitle(appTitle)
                .setContentText(text)
                .setSmallIcon(android.R.drawable.ic_media_play)
                .setOngoing(true)
                .addAction(android.R.drawable.ic_popup_sync, tr("重启", "Restart"), restartPi)
                .addAction(android.R.drawable.ic_menu_close_clear_cancel, tr("停止", "Stop"), stopPi);
        if (pi != null) {
            b.setContentIntent(pi);
        }
        return b.build();
    }
}
