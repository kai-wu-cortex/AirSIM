package com.airsim.phonecontrol;

import android.telecom.Call;

/** Telecom can bind both services while the user is changing the default dialer. */
public final class BackgroundInCallService extends AirSIMInCallService {
    @Override protected boolean presentsUI() { return false; }

    @Override public void onCallAdded(Call call) {
        if (!BackgroundCalls.enabled(this) || BackgroundCalls.defaultDialer(this)) return;
        BackgroundCalls.receivedCall();
        super.onCallAdded(call);
    }
}
