package com.airsim.phonecontrol;

import android.media.*;
import java.util.List;
import static com.airsim.phonecontrol.WeChatHandoffTests.check;

final class WeChatRoutingTests {
    private record Endpoint(List<AudioDeviceInfo> devices) implements AudioRouting {
        public AudioDeviceInfo getRoutedDevice() { return devices.isEmpty() ? null : devices.get(0); }
        public List<AudioDeviceInfo> getRoutedDevices() { return devices; }
    }

    static void test() throws Exception {
        var remote = new AudioDeviceInfo(AudioDeviceInfo.TYPE_REMOTE_SUBMIX);
        var speaker = new AudioDeviceInfo(2);
        var config = new AudioPlaybackConfiguration();
        var audio = new AudioManager();
        for (int sdk : List.of(33, 35, 36, 37)) {
            var routes = new WeChatRoutes(audio, sdk);
            config.devices = List.of();
            audio.policy = List.of();
            check(!routes.playerRemote(config), "unknown output " + sdk);
            audio.policy = List.of(remote);
            check(routes.playerRemote(config), "Android's legacy playback-device field is empty " + sdk);
            audio.policy = List.of(remote, speaker);
            check(!routes.playerRemote(config), "local output in mix " + sdk);
            check(routes.endpointRemote(new Endpoint(List.of(remote))), "virtual route " + sdk);
            check(!routes.endpointRemote(new Endpoint(List.of(speaker))), "speaker " + sdk);
            check(!routes.endpointRemote(new Endpoint(List.of())), "disconnected route " + sdk);
            if (sdk >= 36) {
                audio.policy = List.of(remote);
                config.devices = List.of(remote, speaker);
                check(!routes.playerRemote(config), "actual route overrides predicted devices");
                check(!routes.endpointRemote(new Endpoint(List.of(remote, speaker))), "parallel speaker");
            }
        }
    }
}
