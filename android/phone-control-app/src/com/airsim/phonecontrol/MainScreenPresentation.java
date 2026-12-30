package com.airsim.phonecontrol;

public final class MainScreenPresentation {
    private MainScreenPresentation() {}

    public static String connectionModeTitle(
            boolean vowlanReady,
            boolean cloudEnabled,
            boolean relayConfigured,
            String lastError) {
        // This phone knows which listeners are ready, not which route the
        // remote iPhone selected. Wi-Fi readiness must not hide a Relay error.
        String relay = !cloudEnabled ? "云端已关闭"
                : !relayConfigured ? "云端未配置"
                : lastError != null && !lastError.isBlank() ? "云端链路异常" : "云端已配置";
        if (vowlanReady) return "VoWLAN 就绪 · " + relay;
        return cloudEnabled ? relay : "VoWLAN 未连接";
    }

    public static String connectionModeDetail(
            boolean vowlanReady,
            boolean cloudEnabled,
            boolean relayConfigured,
            String lastError) {
        if (cloudEnabled && relayConfigured && lastError != null && !lastError.isBlank()) {
            return "Relay / Agent 最近错误：" + lastError;
        }
        if (vowlanReady && cloudEnabled && relayConfigured) {
            return "通话链路由 iPhone 选择。自动模式下，局域网和蓝牙均不可用时会尝试云端。";
        }
        if (vowlanReady && !cloudEnabled) return "局域网控制与 PCM 已就绪，云端未开启。";
        if (cloudEnabled && relayConfigured) return "云端 Relay 已配置，等待 Agent 心跳验证";
        if (cloudEnabled) return "云端已开启，但 Relay 或设备注册不完整";
        return "请连接同一 Wi-Fi 或手机热点，或开启并配置云端 Relay";
    }

    public static String formatPairingCode(String code) {
        if (code == null) return "--- ---";
        String digits = code.replaceAll("[^0-9]", "");
        if (digits.length() != 6) return "--- ---";
        return digits.substring(0, 3) + " " + digits.substring(3);
    }

    static String pairingSummary(boolean localMode, boolean smsKeySaved, boolean gatewayListening) {
        String sms = localMode ? "本地模式 · 不使用云端短信"
                : smsKeySaved ? "云端短信加密密钥已保存" : "云端短信加密未启用";
        return sms + "\n" + (gatewayListening ? "配对时本机通话网关已监听" : "配对时本机通话网关尚未就绪");
    }

    public static String voBLEAuthenticationStatus(
            boolean credentialStored, boolean authenticated, String pairingCode) {
        if (authenticated) return "已认证并连接";
        if (!"--- ---".equals(formatPairingCode(pairingCode))) return "请在两端核对安全码";
        if (credentialStored) return "已保存认证凭据 · 等待 iPhone 连接";
        return "等待 iPhone 发起首次配对";
    }

    public static String voBLEPairingCode(String pairingCode) {
        String formatted = formatPairingCode(pairingCode);
        return "--- ---".equals(formatted) ? "等待 iPhone 发起配对" : formatted;
    }

    public static String recentLogLines(String log, String filter, int maximum) {
        if (log == null || log.isBlank() || maximum <= 0) return "暂无 Debug 日志";
        String category = filter == null ? "" : filter.trim();
        String[] lines = log.split("\\R");
        StringBuilder visible = new StringBuilder();
        int count = 0;
        for (int index = lines.length - 1; index >= 0 && count < maximum; index--) {
            String line = lines[index].trim();
            if (line.isEmpty()) continue;
            if (!category.isEmpty() && !"全部".equals(category)
                    && !line.toLowerCase(java.util.Locale.ROOT)
                    .contains(category.toLowerCase(java.util.Locale.ROOT))) continue;
            if (visible.length() > 0) visible.append('\n');
            visible.append(line);
            count++;
        }
        return visible.length() == 0 ? "此分类暂无日志" : visible.toString();
    }

    public static String recentMatchingLogLines(String log, int maximum, String... keywords) {
        if (log == null || log.isBlank() || maximum <= 0) return "暂无相关日志";
        String[] lines = log.split("\\R");
        StringBuilder visible = new StringBuilder();
        int count = 0;
        for (int index = lines.length - 1; index >= 0 && count < maximum; index--) {
            String line = lines[index].trim();
            if (line.isEmpty() || !matchesAny(line, keywords)) continue;
            if (visible.length() > 0) visible.append('\n');
            visible.append(line);
            count++;
        }
        return visible.length() == 0 ? "暂无相关日志" : visible.toString();
    }

    public static String latestContaining(String log, String keyword) {
        if (log == null || log.isBlank() || keyword == null || keyword.isBlank()) return "";
        String[] lines = log.split("\\R");
        for (int index = lines.length - 1; index >= 0; index--) {
            if (lines[index].contains(keyword)) return lines[index].trim();
        }
        return "";
    }

    private static boolean matchesAny(String line, String... keywords) {
        if (keywords == null || keywords.length == 0) return true;
        String lower = line.toLowerCase(java.util.Locale.ROOT);
        for (String keyword : keywords) {
            if (keyword != null && !keyword.isBlank()
                    && lower.contains(keyword.toLowerCase(java.util.Locale.ROOT))) return true;
        }
        return false;
    }

    public static String activitySummary(String line) {
        if (line == null || line.isBlank()) return "无事件内容";
        String value = line.toLowerCase(java.util.Locale.ROOT);
        if (value.contains("pairing_completed")) return "本机已保存 VoWLAN 配对";
        if (value.contains("pairing_started")) return "等待 iPhone 配对";
        if (value.contains("watchdog_created")) return "Agent 守护服务已启动";
        if (value.contains("watchdog_configuration_available")) return "Linux Agent 配置已载入";
        if (value.contains("application_started")) return "应用服务已启动";
        if (value.contains("shizuku_user_service_connected")) return "Shizuku PCM 桥已连接";
        if (value.contains("shizuku_binder_received")) return "Shizuku 已连接";
        if (value.contains("shizuku_permission_granted")) return "Shizuku 权限已授予";
        if (value.contains("vowlan_service_created")) return "VoWLAN 服务已启动";
        if (value.contains("vowlan_service_start_requested")) return "VoWLAN 服务启动中";
        if (value.contains("vowlan_ready")) return "VoWLAN 局域网服务已就绪";
        if (value.contains("vowlan_state") && value.contains("paired=true")
                && value.contains("agent_ready=true") && value.contains("pcm_ready=true")) {
            return "VoWLAN 健康检查通过";
        }
        if (value.contains("http_request_finished") && value.contains("status=200")
                && value.contains("/api/android/status")) {
            return "Linux Agent 状态接口返回 HTTP 200";
        }
        if (value.contains("telecom_call_added")) return "系统通话已接入";
        if (value.contains("telecom_call_removed")) return "系统通话已结束";
        if (value.contains("command_result") && value.contains("success=true")) {
            return "Android 指令执行成功";
        }
        String event = eventBody(line).split("\\s+", 2)[0];
        if (event.isBlank()) return "无事件内容";
        return event;
    }

    public static String logMetadata(String line) {
        if (line == null) return "";
        String[] fields = line.trim().split("\\s+", 4);
        if (fields.length >= 3 && isLogLevel(fields[1]) && fields[2].startsWith("[")) {
            return fields[0] + " · " + fields[1] + " · " + fields[2];
        }
        return "原始记录";
    }

    public static String eventBody(String line) {
        if (line == null) return "";
        String value = line.trim();
        String[] fields = value.split("\\s+", 4);
        if (fields.length == 4 && isLogLevel(fields[1]) && fields[2].startsWith("[")) {
            return fields[3];
        }
        return value;
    }

    public static boolean isErrorLog(String line) {
        return line != null && line.matches("(?s)^\\S+ ERROR \\[.*");
    }

    private static boolean isLogLevel(String value) {
        return "DEBUG".equals(value) || "INFO".equals(value) || "ERROR".equals(value);
    }
}
