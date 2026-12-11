package io.github.androidtvsetup.adbwifi;

import android.app.Activity;
import android.os.Bundle;

/**
 * No UI. Opening it once takes the app out of Android's "stopped" state, which apps start in
 * after install and in which they get no boot broadcast. It also schedules the job right away.
 */
public class MainActivity extends Activity {
    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        KeeperJob.schedule(this);
        finish();
    }
}
