package io.github.androidtvsetup.adbwifi;

import android.app.job.JobInfo;
import android.app.job.JobParameters;
import android.app.job.JobScheduler;
import android.app.job.JobService;
import android.content.ComponentName;
import android.content.Context;
import android.provider.Settings;
import android.util.Log;

/**
 * Turns Wireless debugging (Settings.Global "adb_wifi_enabled") back on after a reboot.
 *
 * Android switches it off at every boot, and switches it off again if it is turned on before
 * Wi-Fi is connected, so this runs as a job that waits for a network, sets it, checks that it
 * stuck, and retries for a few minutes if it didn't.
 */
public class KeeperJob extends JobService {
    static final String TAG = "AdbWifiKeeper";
    static final String KEY = "adb_wifi_enabled";
    private static final int JOB_ID = 4201;
    private static final int ATTEMPTS = 24;          // 24 × 5 s = 2 minutes per run
    private static final long SETTLE_MS = 10_000;  // Android can take several seconds to apply it

    private volatile Thread worker;

    static void schedule(Context ctx) {
        JobScheduler js = ctx.getSystemService(JobScheduler.class);
        JobInfo job = new JobInfo.Builder(JOB_ID, new ComponentName(ctx, KeeperJob.class))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setBackoffCriteria(30_000, JobInfo.BACKOFF_POLICY_LINEAR)
                .build();
        int r = js.schedule(job);
        Log.i(TAG, "scheduled: " + (r == JobScheduler.RESULT_SUCCESS ? "ok" : "failed"));
    }

    static boolean isOn(Context ctx) {
        return Settings.Global.getInt(ctx.getContentResolver(), KEY, 0) == 1;
    }

    /** Returns true once wireless debugging is on and stays on. */
    static boolean enable(Context ctx) {
        if (isOn(ctx)) return true;
        try {
            Settings.Global.putInt(ctx.getContentResolver(), KEY, 1);
        } catch (SecurityException e) {
            Log.e(TAG, "WRITE_SECURE_SETTINGS not granted. Run: adb shell pm grant "
                    + ctx.getPackageName() + " android.permission.WRITE_SECURE_SETTINGS");
            return false;
        }
        try { Thread.sleep(SETTLE_MS); } catch (InterruptedException ignored) { }
        boolean on = isOn(ctx);
        Log.i(TAG, on ? "wireless debugging is on" : "wireless debugging not on yet (Wi-Fi connecting, or waiting for \"Allow on this network\"); will retry");
        return on;
    }

    @Override
    public boolean onStartJob(JobParameters params) {
        worker = new Thread(() -> {
            boolean ok = false;
            for (int i = 0; i < ATTEMPTS && !Thread.currentThread().isInterrupted(); i++) {
                if (enable(this)) { ok = true; break; }
                try { Thread.sleep(5000); } catch (InterruptedException e) { return; }
            }
            // Not on yet (e.g. Wi-Fi still connecting, or an untrusted network): let JobScheduler retry.
            jobFinished(params, !ok);
        }, TAG);
        worker.start();
        return true;
    }

    @Override
    public boolean onStopJob(JobParameters params) {
        Thread t = worker;
        if (t != null) t.interrupt();
        return !isOn(this);
    }
}
