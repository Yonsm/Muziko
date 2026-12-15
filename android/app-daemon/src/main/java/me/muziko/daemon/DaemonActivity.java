package me.muziko.daemon;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.StateListDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.TextUtils;
import android.view.View;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.TextView;
import android.widget.Toast;

import me.muziko.core.MuzikoConfig;
import me.muziko.core.MuzikoService;
import me.muziko.core.PermissionHelper;

import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * 极简保活壳主界面：负责配置监听地址、本地曲库目录、开机自启开关以及查看核心进程日志。
 */
public class DaemonActivity extends Activity {
    private TextView tvStatus;
    private TextView tvLogs;
    private EditText etBind;
    private EditText etMusicDir;
    private EditText etToken;
    private CheckBox cbAutoBoot;
    private CheckBox cbR1;
    private CheckBox cbMcp;
    private Button btnApply;
    private StateListDrawable btnStartBg;
    private StateListDrawable btnStopBg;
    private Boolean lastRunning;
    private String lastAccessUrl = null;
    private String lastStatusText = null;
    private String lastLogsText = null;

    private final Handler handler = new Handler(Looper.getMainLooper());
    private Runnable applyFeedbackTask;
    private final ExecutorService urlExecutor = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "daemon-url-poll");
        t.setDaemon(true);
        return t;
    });
    private volatile boolean urlQueryInFlight = false;
    private final Runnable refreshTask = new Runnable() {
        @Override
        public void run() {
            refreshStatus();
            handler.postDelayed(this, 2000);
        }
    };

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_daemon);

        tvStatus = findViewById(R.id.tvStatus);
        tvLogs = findViewById(R.id.tvLogs);
        etBind = findViewById(R.id.etBind);
        etMusicDir = findViewById(R.id.etMusicDir);
        etToken = findViewById(R.id.etToken);
        cbAutoBoot = findViewById(R.id.cbAutoBoot);
        cbR1 = findViewById(R.id.cbR1);
        cbMcp = findViewById(R.id.cbMcp);
        btnApply = findViewById(R.id.btnSaveApply);

        int padStatus = Math.round(12 * getResources().getDisplayMetrics().density);
        tvStatus.setBackground(focusableBg(0xFF171A23, 0xFF4F8CFF, 6));
        tvStatus.setPadding(padStatus, padStatus, padStatus, padStatus);
        tvStatus.setOnClickListener(v -> {
            if (lastAccessUrl == null || lastAccessUrl.isEmpty()) return;
            ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
            if (cm != null) {
                cm.setPrimaryClip(ClipData.newPlainText("Muziko", lastAccessUrl));
                Toast.makeText(this, R.string.daemon_toast_copied, Toast.LENGTH_SHORT).show();
            }
        });
        int padInput = Math.round(10 * getResources().getDisplayMetrics().density);
        for (EditText et : new EditText[]{etBind, etMusicDir, etToken}) {
            et.setBackground(focusableBg(0xFF171A23, 0xFF4F8CFF, 6));
            et.setPadding(padInput, padInput, padInput, padInput);
        }
        int padCbV = Math.round(2 * getResources().getDisplayMetrics().density);
        int padCbR = Math.round(6 * getResources().getDisplayMetrics().density);
        for (CheckBox cb : new CheckBox[]{cbAutoBoot, cbMcp, cbR1}) {
            int padL = cb.getPaddingLeft();
            cb.setBackground(focusableBg(Color.TRANSPARENT, 0xFF4F8CFF, 6));
            cb.setPadding(padL, padCbV, padCbR, padCbV);
        }
        // Activity.getColor 为 API 23+，R1 等 5.x 设备须走 Resources.getColor
        btnStartBg = focusableBg(getResources().getColor(R.color.daemon_btn_start), Color.WHITE, 6);
        btnStopBg = focusableBg(getResources().getColor(R.color.daemon_btn_stop), Color.WHITE, 6);

        etBind.setText(MuzikoConfig.getBindAddr(this));
        etMusicDir.setText(MuzikoConfig.getMusicDir(this));
        etToken.setText(MuzikoConfig.getToken(this));
        cbAutoBoot.setChecked(MuzikoConfig.isAutoBootEnabled(this));
        cbMcp.setChecked(MuzikoConfig.isMcpEnabled(this));
        cbR1.setChecked(MuzikoConfig.isR1Enabled(this));
        if (!MuzikoService.hasPlugin("mcp")) cbMcp.setVisibility(View.GONE);
        if (!MuzikoService.hasPlugin("r1")) cbR1.setVisibility(View.GONE);

        cbAutoBoot.setOnCheckedChangeListener((buttonView, isChecked) ->
                MuzikoConfig.setAutoBootEnabled(this, isChecked));
        cbR1.setOnCheckedChangeListener((buttonView, isChecked) -> {
            MuzikoConfig.setR1Enabled(this, isChecked);
            if (MuzikoService.isRunning()) Toast.makeText(this, R.string.daemon_toast_restart, Toast.LENGTH_SHORT).show();
        });
        cbMcp.setOnCheckedChangeListener((buttonView, isChecked) -> {
            MuzikoConfig.setMcpEnabled(this, isChecked);
            if (MuzikoService.isRunning()) Toast.makeText(this, R.string.daemon_toast_restart, Toast.LENGTH_SHORT).show();
        });

        // 按钮即状态开关：未运行时启动，运行中则停止；点击时顺带保存当前配置
        btnApply.setOnClickListener(v -> {
            MuzikoConfig.setBindAddr(this, etBind.getText().toString());
            MuzikoConfig.setMusicDir(this, etMusicDir.getText().toString());
            MuzikoConfig.setToken(this, etToken.getText().toString());
            boolean stopping = MuzikoService.isRunning();
            if (stopping) {
                MuzikoService.stop(this);
            } else {
                MuzikoService.start(this, true);
            }
            // 启停都在服务工作线程执行，稍作延迟再提示并刷新，避免提示早于真实状态
            if (applyFeedbackTask != null) handler.removeCallbacks(applyFeedbackTask);
            applyFeedbackTask = () -> {
                applyFeedbackTask = null;
                if (isFinishing() || isDestroyed()) return;
                refreshStatus();
                Toast.makeText(this, stopping ? R.string.daemon_toast_stopped : R.string.daemon_toast_starting,
                        Toast.LENGTH_SHORT).show();
            };
            handler.postDelayed(applyFeedbackTask, 300);
        });

        refreshStatus();
        btnApply.requestFocus();
        PermissionHelper.requestIfNeeded(this);
        MuzikoService.start(this, false);
    }

    @Override
    protected void onResume() {
        super.onResume();
        handler.post(refreshTask);
    }

    @Override
    protected void onPause() {
        handler.removeCallbacks(refreshTask);
        if (applyFeedbackTask != null) {
            handler.removeCallbacks(applyFeedbackTask);
            applyFeedbackTask = null;
        }
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        handler.removeCallbacksAndMessages(null);
        applyFeedbackTask = null;
        urlExecutor.shutdownNow();
        super.onDestroy();
    }

    private StateListDrawable focusableBg(int fillColor, int focusStrokeColor, int radiusDp) {
        float density = getResources().getDisplayMetrics().density;
        float r = radiusDp * density;
        int strokePx = Math.max(2, Math.round(2.5f * density));
        GradientDrawable focused = new GradientDrawable();
        focused.setColor(fillColor);
        focused.setCornerRadius(r);
        focused.setStroke(strokePx, focusStrokeColor);
        GradientDrawable normal = new GradientDrawable();
        normal.setColor(fillColor);
        normal.setCornerRadius(r);
        StateListDrawable sld = new StateListDrawable();
        sld.addState(new int[]{android.R.attr.state_focused}, focused);
        sld.addState(new int[0], normal);
        return sld;
    }

    @SuppressWarnings("deprecation")
    private void applyStatusUi(boolean running, String url) {
        if (lastRunning == null || lastRunning != running) {
            lastRunning = running;
            btnApply.setText(running ? R.string.daemon_btn_stop : R.string.daemon_btn_start);
            btnApply.setBackground(running ? btnStopBg : btnStartBg);
        }
        if (!url.equals(lastAccessUrl)) {
            lastAccessUrl = url;
            boolean hasUrl = !url.isEmpty();
            tvStatus.setClickable(hasUrl);
            tvStatus.setFocusable(hasUrl);
        }
        String detail = !url.isEmpty() ? getString(R.string.daemon_status_running, url) : MuzikoService.getStatusText();
        String nextStatus = running
                ? getString(R.string.daemon_status_fmt, detail)
                : getString(R.string.daemon_status_stopped);
        if (!nextStatus.equals(lastStatusText)) {
            lastStatusText = nextStatus;
            tvStatus.setText(nextStatus);
        }
    }

    private void refreshStatus() {
        boolean running = MuzikoService.isRunning();
        if (!running) {
            applyStatusUi(false, "");
        } else {
            applyStatusUi(true, lastAccessUrl != null ? lastAccessUrl : "");
            if (!urlQueryInFlight && !isDestroyed() && !isFinishing() && !urlExecutor.isShutdown()) {
                urlQueryInFlight = true;
                urlExecutor.execute(() -> {
                    String url = "";
                    try {
                        url = MuzikoService.isRunning() ? MuzikoService.getAccessUrl() : "";
                    } finally {
                        urlQueryInFlight = false;
                    }
                    final String resolvedUrl = url;
                    handler.post(() -> {
                        if (isDestroyed() || isFinishing()) return;
                        boolean nowRunning = MuzikoService.isRunning();
                        applyStatusUi(nowRunning, nowRunning ? resolvedUrl : "");
                    });
                });
            }
        }

        List<String> logs = MuzikoService.getRecentLogs();
        String nextLogs = logs.isEmpty() ? getString(R.string.daemon_logs_waiting) : TextUtils.join("\n", logs);
        if (!nextLogs.equals(lastLogsText)) {
            lastLogsText = nextLogs;
            tvLogs.setText(nextLogs);
        }
    }
}
