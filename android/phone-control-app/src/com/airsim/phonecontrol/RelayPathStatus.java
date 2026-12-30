package com.airsim.phonecontrol;

import org.json.JSONObject;

/** A display snapshot. No registration secrets, URLs or raw diagnostics go into the diagram. */
record RelayPathStatus(boolean hosted, Node android, Node relay, Node phone, Node wake, String guidance,
                       Background background, Channels channels) {
    private RelayPathStatus(boolean hosted, Node android, Node relay, Node phone, Node wake, String guidance) {
        this(hosted, android, relay, phone, wake, guidance, Background.UNKNOWN, null);
    }

    enum Scenario {
        LIVE("实时状态"), NORMAL("各服务正常"), NO_AGENT("安卓无心跳"),
        NO_RELAY("中继不可达"), NO_WAKE("唤醒不可用");

        final String title;
        Scenario(String title) { this.title = title; }
    }
    enum Link { UNKNOWN, READY, WARNING, FAILED, OFF }
    enum Background { UNKNOWN, RESTRICTED, OPTIMIZED, EXEMPT }

    // A battery policy can explain a gap after screen-off. It cannot by itself
    // prove that the Agent lost its network or that a wake request failed.
    String backgroundAction() {
        return switch (background) {
            case RESTRICTED -> "后台运行受限 · 查看设置";
            case OPTIMIZED -> "已启用电池优化 · 查看设置";
            case EXEMPT -> channels != null && channels.lateStandby() ? "检查熄屏限制 · 查看设置" : "";
            case UNKNOWN -> "";
        };
    }
    String backgroundHelp(String manufacturer, String brand) {
        if (backgroundAction().isEmpty()) return "";
        String device = (manufacturer + " " + brand).toLowerCase(java.util.Locale.ROOT);
        if (!device.contains("xiaomi") && !device.contains("redmi") && !device.contains("poco")) return "";
        return "小米手机若熄屏后掉线，可在 AirSIM 应用信息中检查自启动和后台联网，将省电策略设为「无限制」。这可能增加耗电。";
    }

    record Node(String label, Link link) {}
    record Channels(long ageSeconds, Node control, Node media, long standbyGapMS) {
        boolean lateStandby() { return standbyGapMS > ONLINE_MS; }
        static Channels read(JSONObject status, long ageSeconds) {
            Node control = !(status.opt("command_connected") instanceof Boolean connected)
                    ? UNKNOWN : connected ? new Node("已连接", Link.READY) : new Node("重连中", Link.WARNING);
            Node media = switch (status.optString("media_state")) {
                case "idle" -> new Node("无通话", Link.OFF);
                case "connecting" -> new Node("连接中", Link.UNKNOWN);
                case "waiting" -> new Node("等待接听", Link.UNKNOWN);
                case "preparing" -> new Node("等待音频", Link.UNKNOWN);
                case "duplex" -> new Node("双向有数据", Link.READY);
                case "uplink" -> new Node("仅上行", Link.WARNING);
                case "downlink" -> new Node("仅下行", Link.WARNING);
                default -> UNKNOWN;
            };
            return new Channels(ageSeconds, control, media, status.optLong("standby_gap_ms", -1));
        }
    }

    // Match deviceStatusResponse on the Relay. Receipt is evidence of a recent
    // successful round trip, never proof of a working call or APNs delivery.
    static final long ONLINE_MS = 150_000;
    private static final Node UNKNOWN = new Node("未确认", Link.UNKNOWN);
    private static final Node PAUSED = new Node("已暂停", Link.OFF);
    private static final Node HEARTBEAT = new Node("心跳正常", Link.READY);
    private static final Node RELAY_OK = new Node("可达", Link.READY);
    private static final Node PHONE = new Node("待确认", Link.UNKNOWN);

    static RelayPathStatus loading() {
        return new RelayPathStatus(false, UNKNOWN, new Node("检查中", Link.UNKNOWN), UNKNOWN, UNKNOWN,
                "正在读取本机 Agent 状态…");
    }

    static RelayPathStatus readFailed() {
        return new RelayPathStatus(false, new Node("读取失败", Link.FAILED), UNKNOWN, UNKNOWN, UNKNOWN,
                "无法读取本机 Agent 状态。请打开诊断详情检查连接后重试。");
    }

    static RelayPathStatus live(JSONObject status, long now) {
        return live(status, now, Background.UNKNOWN);
    }

    static RelayPathStatus live(JSONObject status, long now, Background policy) {
        boolean hosted = StandaloneAgentStore.isPrivate(status);
        if (status.optBoolean("local_mode") || (status.optBoolean("configured") && !status.optBoolean("cloud_enabled"))) {
            return new RelayPathStatus(hosted, PAUSED, PAUSED, PAUSED, PAUSED,
                    "云端连接已暂停。此页面不会启用云端连接或发送测试推送。");
        }
        if (!status.optBoolean("configured") || status.optString("relay_url").isBlank()) {
            return new RelayPathStatus(hosted, new Node("待配置", Link.OFF), UNKNOWN, UNKNOWN, UNKNOWN,
                    "请在 iPhone 的「连接与设备」中配对本机，并配置云端 Relay。");
        }
        long received = status.optLong("last_heartbeat_ms", 0);
        boolean stamped = received > 0 && received <= now;
        boolean fresh = stamped && now - received <= ONLINE_MS;
        boolean error = !status.optString("last_error").isBlank();
        Node agent = fresh ? HEARTBEAT : stamped ? new Node("心跳超时", Link.FAILED)
                : status.has("last_heartbeat_ms") ? new Node("待心跳", Link.UNKNOWN) : UNKNOWN;
        Node relay = error ? new Node("最近异常", Link.WARNING) : fresh ? RELAY_OK : UNKNOWN;
        Node notification = hosted ? new Node("由 iPhone 管理", Link.UNKNOWN)
                : status.optBoolean("call_push_ready") && status.optBoolean("message_push_ready")
                        ? new Node("推送已配置", Link.READY) : new Node("配置不完整", Link.WARNING);
        String advice;
        if (error) advice = "Agent 上次请求出现异常。请查看诊断详情中的最近错误。";
        else if (!status.has("last_heartbeat_ms")) advice = "此 Agent 未提供心跳时间，请在 iPhone 的「云端 Relay」中检查。";
        else if (!stamped) advice = "等待本机收到 Relay 的心跳回执。已保存服务器地址，尚未确认可达。";
        else if (!fresh) advice = "超过 150 秒未收到心跳回执。请检查网络。若只在熄屏后出现，请检查 AirSIM 的后台联网和省电限制。";
        else if (hosted) advice = "请在 iPhone 的「云端 Relay」中确认前台连接和锁屏唤醒授权。";
        else if (notification.link == Link.WARNING) advice = "请在 iPhone 检查通知权限并同步推送配置。";
        else advice = "本机与 Relay 最近通信正常。请用实际来电或短信确认 iPhone 收到提醒。";
        Channels channels = Channels.read(status, stamped ? (now - received) / 1000 : -1);
        if (fresh && !error && channels.control().link() == Link.WARNING)
            advice = "已收到心跳回执，控制连接正在恢复。接听和挂断指令可能延迟。";
        if (fresh && channels.lateStandby())
            advice = "上次熄屏期间，心跳间隔达到 " + (channels.standbyGapMS() / 1000)
                    + " 秒，超过 150 秒。当前心跳已恢复。" + (channels.control().link() == Link.WARNING ? "控制连接正在恢复。" : "");
        return new RelayPathStatus(hosted, agent, relay, PHONE, notification, advice, policy, channels);
    }

    /** Examples never borrow a live result, enable cloud access or write preferences. */
    static RelayPathStatus example(Scenario scenario, boolean enabled) {
        if (scenario == Scenario.LIVE) throw new IllegalArgumentException("Live state requires an Agent response");
        boolean lost = scenario == Scenario.NO_RELAY;
        Node agent = lost ? UNKNOWN : scenario == Scenario.NO_AGENT ? new Node("心跳超时", Link.FAILED) : HEARTBEAT;
        Node relay = lost ? new Node("连接失败", Link.FAILED) : RELAY_OK;
        Node phone = lost ? new Node("重连中", Link.FAILED) : new Node("前台在线", Link.READY);
        Node wake = !enabled ? new Node("已关闭", Link.OFF) : scenario == Scenario.NO_WAKE
                ? new Node("不可用", Link.FAILED) : new Node("已授权", Link.READY);
        String advice;
        if (lost) advice = "中继不可达。请检查服务器和网络，官方唤醒无法代替通话中继。";
        else if (scenario == Scenario.NO_AGENT) advice = "安卓心跳超时。若亮屏后恢复，请检查 AirSIM 的后台联网和省电限制。";
        else if (wake.link != Link.READY) advice = "保持 AirSIM 在前台接听。离线短信会在下次打开时补收。";
        else advice = "锁屏时可接收来电和短信提醒。通话音频仍走自建 Relay。";
        return new RelayPathStatus(true, agent, relay, phone, wake, advice);
    }
}
