package io.github.androidtvsetup.adbwifi;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.util.Log;

/** At boot (and after an update of this app), schedule the job that turns wireless debugging on. */
public class BootReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context ctx, Intent intent) {
        Log.i(KeeperJob.TAG, "received " + intent.getAction());
        KeeperJob.schedule(ctx);
    }
}
