package com.airsim.phonecontrol;

import android.media.AudioDeviceInfo;
import android.media.AudioManager;
import android.media.AudioPlaybackConfiguration;
import android.media.AudioRouting;

import java.lang.reflect.Method;
import java.util.List;

/** Never accept a physical or duplicated local sink. Build SDK is 35, device may be newer. */
final class WeChatRoutes {
    private final AudioManager audio;
    private final Method clientDevices, endpointDevices;

    WeChatRoutes(AudioManager audio, int sdk) throws NoSuchMethodException {
        this.audio = audio;
        endpointDevices = sdk >= 36 ? AudioRouting.class.getMethod("getRoutedDevices") : null;
        Method devices = null;
        if (sdk >= 36) {
            try { devices = AudioPlaybackConfiguration.class.getMethod("getAudioDeviceInfos"); }
            catch (NoSuchMethodException ignored) { /* optional on vendor builds */ }
        }
        clientDevices = devices;
    }

    boolean playerRemote(AudioPlaybackConfiguration client) throws ReflectiveOperationException {
        if (clientDevices != null) {
            Object active = clientDevices.invoke(client);
            if (active instanceof List<?> devices && !devices.isEmpty()) return onlyRemote(devices);
        } else if (endpointDevices == null) {
            AudioDeviceInfo legacy = client.getAudioDeviceInfo();
            if (legacy != null) return remote(legacy);
        }
        // API 36 deprecated getAudioDeviceInfo because that field was never populated
        // on AOSP. Check the communication policy as well as both real I/O endpoints.
        return onlyRemote(audio.getAudioDevicesForAttributes(client.getAudioAttributes()));
    }

    boolean endpointRemote(AudioRouting endpoint) throws ReflectiveOperationException {
        if (endpointDevices == null) return remote(endpoint.getRoutedDevice());
        Object active = endpointDevices.invoke(endpoint);
        return active instanceof List<?> devices && onlyRemote(devices);
    }

    static boolean remote(AudioDeviceInfo device) {
        return device != null && device.getType() == AudioDeviceInfo.TYPE_REMOTE_SUBMIX;
    }

    private static boolean onlyRemote(List<?> devices) {
        if (devices == null || devices.isEmpty()) return false;
        for (Object device : devices) {
            if (!(device instanceof AudioDeviceInfo info) || !remote(info)) return false;
        }
        return true;
    }
}
