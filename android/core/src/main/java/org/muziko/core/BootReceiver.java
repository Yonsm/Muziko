package org.muziko.core;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/**
 * 开机自启广播接收器：适合 R1 音箱、电视盒子或备用旧手机作为常驻家庭音乐服务。
 */
public class BootReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        if (intent == null || !Intent.ACTION_BOOT_COMPLETED.equals(intent.getAction())) {
            return;
        }
        if (!MuzikoConfig.isAutoBootEnabled(context)) {
            return;
        }
        MuzikoService.start(context, false);
    }
}
