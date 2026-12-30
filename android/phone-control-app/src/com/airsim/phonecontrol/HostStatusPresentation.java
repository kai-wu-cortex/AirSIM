package com.airsim.phonecontrol;

/** Availability of a listener does not tell us which route the paired iPhone selected. */
final class HostStatusPresentation {
    private HostStatusPresentation() {}

    record Connection(String heading, String transport, String symbol, boolean needsPairing) {}

    static Connection connection(boolean paired, boolean lanReady, boolean bleActive, boolean blePaired,
                                 boolean relayConfigured, boolean relayError, String activeMedia) {
        if (activeMedia != null && !activeMedia.isBlank() && !activeMedia.equals("未建立远端媒体")) {
            return new Connection("通话中", activeMedia, "call", false);
        }
        if (bleActive) return new Connection("已连接", "VoBLE", "bluetooth", false);
        if (lanReady && paired) return new Connection("已就绪", "VoWLAN", "wifi", false);
        if (relayConfigured && !relayError) return new Connection("已配置", "云端", "cloud", false);
        if (paired) return new Connection("已配对", "VoWLAN", "wifi", false);
        if (blePaired) return new Connection("已配对", "VoBLE", "bluetooth", false);
        return new Connection("尚未配对", "待连接", "android", true);
    }

    static String relay(boolean checked, boolean enabled, boolean configured, boolean error, boolean custom) {
        if (error) return "需检查";
        if (!checked) return "待检测";
        if (!enabled) return "已关闭";
        if (!configured) return "未配置";
        return custom ? "自建" : "已配置";
    }
}
