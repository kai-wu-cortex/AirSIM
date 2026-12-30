package com.airsim.phonecontrol;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;

/** Bounded fall-back for sleeping CPUs. The system may batch idle alarms; only a
 * successful authenticated response is ever recorded as a heartbeat. */
final class RelayStandbyMonitor implements AutoCloseable {
    enum Event { SCREEN, RESUME, HANDOVER, RESTORED, ALARM, PROBE, TICK }
    private final Context context;
    private final java.util.function.Consumer<Event> onChange;
    private final PowerManager power;
    private final ConnectivityManager networks;
    private final AlarmManager alarms;
    private final PendingIntent alarm;
    private final RelayNetworkState<Network> path = new RelayNetworkState<>();
    private long scheduled = -1;
    private boolean startedOffline;
    private boolean registered, observing, stopped;

    RelayStandbyMonitor(Context context, java.util.function.Consumer<Event> onChange) {
        this.context = context;
        this.onChange = onChange;
        power = context.getSystemService(PowerManager.class);
        networks = context.getSystemService(ConnectivityManager.class);
        alarms = context.getSystemService(AlarmManager.class);
        alarm = PendingIntent.getBroadcast(context, 0,
            new Intent(context, StandaloneAgentService.HeartbeatAlarm.class),
            PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    private final BroadcastReceiver screen = new BroadcastReceiver() {
        @Override public void onReceive(Context c, Intent intent) {
            String action = intent.getAction();
            boolean resume = Intent.ACTION_SCREEN_ON.equals(action) || Intent.ACTION_USER_PRESENT.equals(action)
                || (PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED.equals(action)
                    && power != null && !power.isDeviceIdleMode());
            onChange.accept(resume ? Event.RESUME : Event.SCREEN);
        }
    };

    private final ConnectivityManager.NetworkCallback callback = new ConnectivityManager.NetworkCallback() {
        @Override public void onAvailable(Network network) {
            if (path.available(network)) onChange.accept(Event.HANDOVER);
            else if (startedOffline) onChange.accept(Event.RESTORED);
            startedOffline = false;
        }
        @Override public void onLost(Network network) { path.lost(network); }
        @Override public void onCapabilitiesChanged(Network network, NetworkCapabilities caps) {
            if (path.validated(network, caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)))
                onChange.accept(Event.RESTORED);
        }
        @Override public void onBlockedStatusChanged(Network network, boolean blocked) {
            if (path.blocked(network, blocked)) onChange.accept(Event.RESTORED);
        }
    };

    void start() {
        IntentFilter filter = new IntentFilter(Intent.ACTION_SCREEN_OFF);
        filter.addAction(Intent.ACTION_SCREEN_ON);
        filter.addAction(Intent.ACTION_USER_PRESENT);
        filter.addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED);
        try {
            if (android.os.Build.VERSION.SDK_INT >= 33)
                context.registerReceiver(screen, filter, Context.RECEIVER_NOT_EXPORTED);
            else context.registerReceiver(screen, filter);
            registered = true;
        } catch (RuntimeException e) { BridgeLog.error("standalone_screen_monitor_failed", e); }
        try {
            if (networks != null) {
                startedOffline = networks.getActiveNetwork() == null;
                networks.registerDefaultNetworkCallback(callback, new Handler(Looper.getMainLooper()));
                observing = true;
            }
        } catch (RuntimeException e) { BridgeLog.error("standalone_network_monitor_failed", e); }
    }

    boolean screenOff() { return power != null && !power.isInteractive(); }

    synchronized void schedule(long at) {
        if (stopped || alarms == null || scheduled == at) return;
        try {
            if (at < 0) alarms.cancel(alarm);
            else alarms.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP,
                Math.max(SystemClock.elapsedRealtime() + 1_000, at), alarm);
            scheduled = at;
        } catch (RuntimeException denied) {
            if (scheduled != -2) BridgeLog.info("standalone_alarm_deferred");
            scheduled = -2;
        }
    }

    @Override public synchronized void close() {
        schedule(-1);
        stopped = true;
        if (registered) context.unregisterReceiver(screen);
        if (observing) networks.unregisterNetworkCallback(callback);
        registered = observing = false;
    }
}
