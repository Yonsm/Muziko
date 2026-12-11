package me.muziko.daemon;

import android.app.Activity;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.TextView;
import android.widget.Toast;

import me.muziko.core.MuzikoConfig;
import me.muziko.core.MuzikoService;
import me.muziko.core.PermissionHelper;

import java.util.List;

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
    private Button btnApply;

    private final Handler handler = new Handler(Looper.getMainLooper());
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
        btnApply = findViewById(R.id.btnSaveApply);

        etBind.setText(MuzikoConfig.getBindAddr(this));
        etMusicDir.setText(MuzikoConfig.getMusicDir(this));
        etToken.setText(MuzikoConfig.getToken(this));
        cbAutoBoot.setChecked(MuzikoConfig.isAutoBootEnabled(this));

        cbAutoBoot.setOnCheckedChangeListener((buttonView, isChecked) ->
                MuzikoConfig.setAutoBootEnabled(this, isChecked));

        // 按钮即状态开关：未运行时启动，运行中则停止；点击时顺带保存当前配置
        btnApply.setOnClickListener(v -> {
            MuzikoConfig.setBindAddr(this, etBind.getText().toString());
            MuzikoConfig.setMusicDir(this, etMusicDir.getText().toString());
            MuzikoConfig.setToken(this, etToken.getText().toString());
            MuzikoConfig.setAutoBootEnabled(this, cbAutoBoot.isChecked());
            boolean stopping = MuzikoService.isRunning();
            if (stopping) {
                MuzikoService.stop(this);
            } else {
                MuzikoService.start(this, true);
            }
            // 启停都在服务工作线程执行，稍作延迟再提示并刷新，避免提示早于真实状态
            handler.postDelayed(() -> {
                refreshStatus();
                Toast.makeText(this, stopping ? R.string.daemon_toast_stopped : R.string.daemon_toast_starting,
                        Toast.LENGTH_SHORT).show();
            }, 300);
        });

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
        super.onPause();
    }

    @SuppressWarnings("deprecation")
    private void refreshStatus() {
        boolean running = MuzikoService.isRunning();
        btnApply.setText(running ? R.string.daemon_btn_stop : R.string.daemon_btn_start);
        // Activity.getColor 为 API 23+，R1 等 5.x 设备须走 Resources.getColor
        btnApply.setBackgroundColor(
                getResources().getColor(running ? R.color.daemon_btn_stop : R.color.daemon_btn_start));
        tvStatus.setText(running
                ? getString(R.string.daemon_status_fmt, MuzikoService.getStatusText())
                : getString(R.string.daemon_status_stopped));

        List<String> logs = MuzikoService.getRecentLogs();
        if (logs.isEmpty()) {
            tvLogs.setText(R.string.daemon_logs_waiting);
            return;
        }
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < logs.size(); i++) {
            if (i > 0) {
                sb.append('\n');
            }
            sb.append(logs.get(i));
        }
        tvLogs.setText(sb.toString());
    }
}
