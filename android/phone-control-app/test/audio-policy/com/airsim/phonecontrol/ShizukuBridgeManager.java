package com.airsim.phonecontrol;

/** Replace only the external privileged Binder/AudioManager boundary. */
final class ShizukuBridgeManager {
    static boolean recentBearerRelease(int slot, long end) { return false; }
    static final ShizukuBridgeManager INSTANCE = new ShizukuBridgeManager();
    static ShizukuBridgeManager get(android.content.Context context) { return INSTANCE; }
    final Platform platform = new Platform();
    LocalOutputMuteController output = new LocalOutputMuteController(platform);
    boolean watchdog;
    boolean mutedAtPolicyChange;
    void refreshCallAudioVolumePolicy() { mutedAtPolicyChange = platform.muted; }
    String lastTransport = PrivilegedBridgeProtocol.TRANSPORT_VOWLAN;
    void setLocalOutputMuted(boolean value) {
        setLocalOutputMuted(value, PrivilegedBridgeProtocol.TRANSPORT_VOWLAN);
    }
    void setLocalOutputMuted(boolean value, String transport) {
        lastTransport = transport;
        try { output.setMuted(value); }
        catch (Exception error) { throw new AssertionError(error); }
    }
    void updateAudioWatchdog(boolean active, String key, String transports) { watchdog = active; }
    static final class Platform implements LocalOutputMuteController.Backend {
        boolean muted;
        int volume = 6;
        public boolean isMuted() { return muted; }
        public int volume() { return volume; }
        public int minimumVolume() { return 1; }
        public void setMuted(boolean value) { muted = value; }
        public void setVolume(int value) { volume = value; }
    }
}
