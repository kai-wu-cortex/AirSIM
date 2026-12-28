package com.airsim.phonecontrol;

import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothManager;
import android.bluetooth.le.AdvertiseCallback;
import android.bluetooth.le.AdvertiseData;
import android.bluetooth.le.AdvertiseSettings;
import android.bluetooth.le.BluetoothLeAdvertiser;
import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelUuid;
import android.os.SystemClock;

import java.io.IOException;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Enumeration;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.BiConsumer;

/** Separate from VoBLE. One instance per foreground pairing window, owned by the UI thread. */
final class NearbyPairingAdvertiser {
    private static final ExecutorService NETWORK = Executors.newSingleThreadExecutor();
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Context context;
    private final String session;
    private final int port;
    private final long expiry;
    private final BiConsumer<Boolean, String> status;
    private BluetoothLeAdvertiser advertiser;
    private AdvertiseCallback callback;
    private byte[] packet;
    private long nextCheck;
    private long startDeadline;
    private int generation;
    private boolean checking;
    private boolean active;

    NearbyPairingAdvertiser(Context context, String session, int port, long expiry,
                            BiConsumer<Boolean, String> status) {
        this.context = context.getApplicationContext();
        this.session = session;
        this.port = port;
        this.expiry = expiry;
        this.status = status;
    }

    boolean isActive() { return active && System.currentTimeMillis() < expiry; }

    // Called from the existing countdown. Do not enumerate interfaces on the main thread.
    void refresh() {
        if (System.currentTimeMillis() >= expiry) { pause(); return; }
        // Some devices return from startAdvertising without invoking either callback.
        if (callback != null && !active && SystemClock.elapsedRealtime() >= startDeadline) {
            failed("蓝牙广播启动超时，可使用配对码");
            return;
        }
        if (checking || SystemClock.elapsedRealtime() < nextCheck) return;
        checking = true;
        int expected = generation;
        NETWORK.execute(() -> {
            byte[] data = discover();
            main.post(() -> {
                if (expected != generation) return;
                checking = false;
                if (System.currentTimeMillis() >= expiry) { pause(); return; }
                nextCheck = SystemClock.elapsedRealtime() + 2_000;
                try { advertise(data); }
                catch (RuntimeException error) {
                    failed("蓝牙广播不可用，可使用配对码");
                }
            });
        });
    }

    private byte[] discover() {
        try {
            List<InetAddress> wifi = new ArrayList<>();
            List<InetAddress> hotspot = new ArrayList<>();
            Enumeration<NetworkInterface> networks = NetworkInterface.getNetworkInterfaces();
            while (networks != null && networks.hasMoreElements()) {
                NetworkInterface network = networks.nextElement();
                if (!network.isUp() || network.isLoopback()) continue;
                Enumeration<InetAddress> addresses = network.getInetAddresses();
                while (addresses.hasMoreElements()) {
                    InetAddress address = addresses.nextElement();
                    if (address instanceof Inet4Address && address.isSiteLocalAddress()
                            && VoWLANListenerPlan.isLocalInterface(network.getName(), address.getHostAddress())) {
                        (network.getName().startsWith("wlan") ? wifi : hotspot).add(address);
                    }
                }
            }
            // Give the hotspot a slot even when wlan0 has multiple private addresses.
            wifi.addAll(Math.min(1, wifi.size()), hotspot);
            return NearbyPairingPacket.encode(session, port, wifi);
        } catch (IOException | RuntimeException ignored) {
            return null;
        }
    }

    private void advertise(byte[] data) {
        if (data == null) {
            stop();
            status.accept(false, "靠近配对需要 Wi-Fi 或手机热点");
            return;
        }
        BluetoothManager manager = context.getSystemService(BluetoothManager.class);
        BluetoothAdapter adapter = manager == null ? null : manager.getAdapter();
        if (adapter == null || !adapter.isEnabled()) {
            stop();
            status.accept(false, adapter == null ? "此设备不支持靠近配对" : "开启蓝牙即可使用靠近配对");
            return;
        }
        if (Arrays.equals(data, packet)) return;
        stop();
        advertiser = adapter.getBluetoothLeAdvertiser();
        if (advertiser == null) {
            failed("此设备暂不支持蓝牙广播，可使用配对码");
            return;
        }
        ParcelUuid service = new ParcelUuid(NearbyPairingPacket.SERVICE);
        AdvertiseSettings settings = new AdvertiseSettings.Builder()
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
                .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_LOW)
                .setConnectable(false)
                .setTimeout((int) Math.max(1L, Math.min(120_000L, expiry - System.currentTimeMillis())))
                .build();
        AdvertiseData primary = new AdvertiseData.Builder().addServiceUuid(service).build();
        AdvertiseData response = new AdvertiseData.Builder().addServiceData(service, data).build();
        BluetoothLeAdvertiser owner = advertiser;
        packet = data;
        startDeadline = SystemClock.elapsedRealtime() + 6_000;
        callback = new AdvertiseCallback() {
            @Override public void onStartSuccess(AdvertiseSettings settingsInEffect) {
                if (callback != this || System.currentTimeMillis() >= expiry) {
                    stopQuietly(owner, this);
                    return;
                }
                active = true;
                status.accept(true, "靠近配对  #" + NearbyPairingPacket.tag(session));
            }

            @Override public void onStartFailure(int code) {
                if (callback != this) return;
                failed(code == ADVERTISE_FAILED_TOO_MANY_ADVERTISERS
                        ? "蓝牙广播通道已满，可使用配对码" : "靠近配对暂不可用，可使用配对码");
            }
        };
        status.accept(false, "正在开启靠近配对…");
        advertiser.startAdvertising(settings, primary, response, callback);
    }

    void pause() {
        generation++;
        checking = false;
        nextCheck = 0;
        stop();
    }

    private void failed(String message) {
        pause();
        nextCheck = SystemClock.elapsedRealtime() + 10_000;
        status.accept(false, message);
    }

    private void stop() {
        AdvertiseCallback old = callback;
        callback = null;
        packet = null;
        if (active) {
            active = false;
            status.accept(false, "靠近配对已暂停");
        }
        if (old != null) stopQuietly(advertiser, old);
        advertiser = null;
    }

    private static void stopQuietly(BluetoothLeAdvertiser owner, AdvertiseCallback callback) {
        try { owner.stopAdvertising(callback); } catch (RuntimeException ignored) {}
    }
}
