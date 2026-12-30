package com.airsim.phonecontrol;

import org.json.JSONObject;

import static com.airsim.phonecontrol.RelayPathStatus.*;
import static com.airsim.phonecontrol.RelayPathStatus.Link.*;

public final class RelayPathStatusTests {
    private static final long NOW = 1_800_000_000_000L;

    public static void main(String[] args) throws Exception {
        JSONObject data = new JSONObject();
        assert loading().relay().link() == UNKNOWN;
        assert readFailed().relay().link() == UNKNOWN;
        assert live(data, NOW).android().link() == OFF;
        data.put("configured",true).put("cloud_enabled",true).put("relay_url","https://example.test")
                .put("relay_mode","private_v1").put("alert_token","private-token");
        assert live(data, NOW).relay().link() == UNKNOWN : "configuration alone cannot confirm heartbeat";
        assert live(data, NOW).android().label().equals("未确认") : "legacy agents do not report heartbeat";
        assert live(data.put("last_heartbeat_ms", 0), NOW).android().label().equals("待心跳");
        data.put("last_heartbeat_ms", NOW - ONLINE_MS);
        RelayPathStatus recent = live(data, NOW);
        assert recent.hosted() && recent.android().link() == READY && recent.relay().link() == READY;
        assert recent.phone().link() == UNKNOWN && recent.wake().link() == UNKNOWN;
        assert !recent.toString().contains("example.test") && !recent.toString().contains("private-token");
        assert live(data,NOW,Background.OPTIMIZED).backgroundAction().contains("电池优化");
        assert live(data,NOW,Background.RESTRICTED).backgroundAction().contains("后台运行受限");
        assert recent.backgroundAction().isEmpty();
        assert recent.channels().control().link() == UNKNOWN && recent.channels().media().link() == UNKNOWN;
        JSONObject state = new JSONObject(data.toString()).put("command_connected",false).put("media_state","idle");
        var online = live(state, NOW, Background.OPTIMIZED);
        assert online.android().link() == READY && online.channels().ageSeconds() == 150;
        assert online.channels().control().link() == WARNING && online.channels().media().link() == OFF;
        assert online.backgroundHelp("Xiaomi","Redmi").contains("无限制");
        assert online.backgroundHelp("Google","Pixel").isEmpty();
        assert online.backgroundHelp("QUALCOMM","POCO").contains("自启动");
        assert live(state, NOW, Background.EXEMPT).backgroundHelp("Xiaomi","Redmi").isEmpty();
        state.put("standby_gap_ms",369_000).put("command_connected",true).put("media_state","idle");
        var recovered = live(state, NOW, Background.EXEMPT);
        assert recovered.guidance().contains("369") && recovered.guidance().contains("熄屏");
        assert recovered.backgroundHelp("Xiaomi","Redmi").contains("无限制");
        assert recovered.android().link() == READY && recovered.channels().control().link() == READY;
        state.remove("standby_gap_ms");
        state.put("command_connected",true).put("media_state","duplex");
        var expired = live(state, NOW + 1);
        assert expired.android().link() == FAILED && expired.channels().control().link() == READY;
        assert expired.channels().media().link() == READY && expired.channels().media().label().contains("双向");
        assert live(state.put("media_state","downlink"), NOW).channels().media().link() == WARNING;
        assert live(state.put("media_state","sensitive-unknown"), NOW).channels().media().link() == UNKNOWN;
        assert !live(state, NOW).toString().contains("sensitive-unknown");
        assert live(state.put("cloud_enabled",false), NOW, Background.RESTRICTED).channels() == null;
        assert live(data,NOW,Background.EXEMPT).backgroundAction().isEmpty();
        RelayPathStatus sleeping = live(data, NOW + 1, Background.OPTIMIZED);
        assert sleeping.android().link() == FAILED && sleeping.guidance().contains("熄屏");
        assert sleeping.backgroundAction().contains("查看设置");
        assert sleeping.wake().link() == UNKNOWN && sleeping.phone().link() == UNKNOWN;
        assert loading().backgroundAction().isEmpty();
        assert readFailed().backgroundAction().isEmpty();
        assert live(data, NOW + 1).relay().link() == UNKNOWN;
        assert live(data.put("last_heartbeat_ms", NOW + 1), NOW).android().link() == UNKNOWN;
        data.put("last_heartbeat_ms", NOW).put("last_error","private-error");
        assert live(data, NOW).relay().link() == WARNING;
        assert !live(data,NOW).toString().contains("private-error");
        data.remove("last_error");
        data.remove("relay_mode");
        assert !live(data,NOW).hosted() && live(data,NOW).wake().link() == WARNING;
        data.put("message_push_ready",true).put("call_push_ready",true);
        assert live(data, NOW).wake().link() == READY && live(data, NOW).phone().link() == UNKNOWN;
        assert live(data.put("cloud_enabled",false), NOW).relay().link() == OFF;
        assert live(data.put("cloud_enabled",true).put("local_mode",true), NOW).wake().link() == OFF;
        assert live(data, NOW, Background.RESTRICTED).backgroundAction().isEmpty();
        for (Scenario s : Scenario.values()) {
            if (s == Scenario.LIVE) continue;
            assert example(s,false).wake().link() == OFF;
            assert example(s,true).hosted();
            assert example(s,true).backgroundAction().isEmpty();
        }
        assert example(Scenario.NO_RELAY,true).relay().link() == FAILED;
        assert example(Scenario.NO_AGENT,true).android().link() == FAILED;
        assert example(Scenario.NO_WAKE,true).wake().link() == FAILED;
        assert example(Scenario.NO_WAKE,true).phone().link() == READY;
        assert live(data,NOW).relay().link() == OFF : "preview must not affect live connectivity";
        System.out.println("RelayPathStatusTests passed");
    }
}
