package com.airsim.phonecontrol;

import android.content.Context;
import android.content.SharedPreferences;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.Enumeration;

public final class AppConfig {
    public static final String DEFAULT_ENDPOINT = "http://10.185.5.25:8575";
    public static final String MODE_REMOTE_SILENT = "remote_silent";
    public static final String MODE_LOCAL_AND_PUSH = "local_and_push";
    private static final String FILE = "control";

    private AppConfig() {}

    public static String endpoint(Context context) {
		if (RuntimeMode.isStandalone(context)) return "embedded://agent";
		String discovered = discoverAVFEndpoint();
		if (!discovered.isEmpty()) {
            BridgeLog.debug("agent_endpoint_discovered source=avf endpoint=" + discovered);
            return discovered;
        }
        String fallback = preferences(context).getString("endpoint", DEFAULT_ENDPOINT);
        if (fallback != null && fallback.endsWith(":7575")) {
            fallback = fallback.substring(0, fallback.length() - 5) + ":8575";
        }
        BridgeLog.debug("agent_endpoint_selected source=saved endpoint=" + fallback);
        return fallback;
    }

    public static String token(Context context) {
        if (RuntimeMode.isStandalone(context)) return "standalone-in-process";
        return preferences(context).getString("token", "");
    }

	public static String installerEndpoint(Context context) {
		return AVFNetworkPolicy.installerEndpointForAgent(endpoint(context));
	}

    public static String callAudioVolumeSelection(Context context) {
        var prefs = preferences(context);
        String value = prefs.getString("call_audio_volume", "auto");
        String normalized = LocalOutputMuteController.normalizeSelection(value);
        if (!normalized.equals(value)) prefs.edit().putString("call_audio_volume", normalized).apply();
        return normalized;
    }

    public static void setCallAudioVolumeSelection(Context context, String value) {
        preferences(context).edit().putString("call_audio_volume",
                LocalOutputMuteController.normalizeSelection(value)).apply();
    }

    private static final String LOCAL_ISOLATION = "remote_call_local_isolation";

    static LocalOutputMuteController.Isolation localIsolation(Context context) {
        return LocalOutputMuteController.Isolation.fromPreference(
                preferences(context).getString(LOCAL_ISOLATION, "off"));
    }

    static void setLocalIsolation(Context context, LocalOutputMuteController.Isolation mode) {
        var editor = preferences(context).edit().putString(LOCAL_ISOLATION, mode.key);
        if (mode != LocalOutputMuteController.Isolation.FULL) editor.putBoolean(MIXED_UPLINK, false);
        editor.apply();
    }

    static String callAudioVolumePolicy(Context context) {
        return localIsolation(context).policy(callAudioVolumeSelection(context),
                android.os.Build.MANUFACTURER, android.os.Build.MODEL);
    }

    private static final String MIXED_UPLINK = "virtual_handsfree_mixed_uplink_v1";

    static boolean supportsMixedUplink(Context context) {
        boolean debug = (context.getApplicationInfo().flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0;
        return HandsfreeHello.Route.supportsMixed(android.os.Build.VERSION.SDK_INT,
                RuntimeMode.isStandalone(context), android.os.Build.MODEL, debug);
    }

    static HandsfreeHello.Route handsfreeRoute(Context context) {
        // Fix3 used a separate opt-in. Only honor it with explicit full isolation.
        var prefs = preferences(context);
        boolean optedIn = prefs.getBoolean(MIXED_UPLINK,
                prefs.getBoolean("rmx3888_handsfree_standard_tx", false));
        return HandsfreeHello.Route.select(supportsMixedUplink(context),
                localIsolation(context).permitsMixed(virtualHandsfree(context)), optedIn);
    }

    static void mixedUplink(Context context, boolean enabled) {
        preferences(context).edit().putBoolean(MIXED_UPLINK,
                enabled && localIsolation(context).permitsMixed(virtualHandsfree(context)) && supportsMixedUplink(context)).apply();
    }

    static boolean virtualHandsfree(Context context) {
        return android.os.Build.VERSION.SDK_INT >= 33 && RuntimeMode.isStandalone(context)
                && preferences(context).getBoolean("virtual_handsfree", false);
    }

    static void virtualHandsfree(Context context, boolean enabled) {
        var editor = preferences(context).edit().putBoolean("virtual_handsfree", enabled);
        if (!enabled) editor.putBoolean(MIXED_UPLINK, false);
        editor.apply();
    }

    public static String mode(Context context) {
        return preferences(context).getString("mode", MODE_REMOTE_SILENT);
    }

    public static boolean configured(Context context) {
        if (RuntimeMode.isStandalone(context)) return true;
        return !token(context).isEmpty();
    }

    public static boolean debugEnabled(Context context) {
        return preferences(context).getBoolean("debug_enabled", true);
    }

    public static void setDebugEnabled(Context context, boolean enabled) {
        preferences(context).edit().putBoolean("debug_enabled", enabled).apply();
    }

    public static void setMode(Context context, String mode) {
        String normalized = MODE_LOCAL_AND_PUSH.equals(mode) ? MODE_LOCAL_AND_PUSH : MODE_REMOTE_SILENT;
        preferences(context).edit().putString("mode", normalized).apply();
        if (RuntimeMode.isStandalone(context)) StandaloneAgentService.start(context);
        BridgeLog.info("call_mode_changed mode=" + normalized);
    }

    public static void save(Context context, String endpoint, String token, String mode) {
        if (RuntimeMode.isStandalone(context)) {
            String normalizedMode = MODE_LOCAL_AND_PUSH.equals(mode) ? MODE_LOCAL_AND_PUSH : MODE_REMOTE_SILENT;
            preferences(context).edit().putString("mode", normalizedMode).apply();
            StandaloneAgentService.start(context);
            return;
        }
        String normalizedEndpoint = endpoint == null ? "" : endpoint.trim();
        if (!AVFNetworkPolicy.isAgentEndpoint(normalizedEndpoint)) {
            throw new IllegalArgumentException("Agent 必须使用 AVF 私网 HTTP 地址");
        }
		while (normalizedEndpoint.endsWith("/")) normalizedEndpoint = normalizedEndpoint.substring(0, normalizedEndpoint.length() - 1);
        if (token == null || token.trim().length() < 24) {
            throw new IllegalArgumentException("控制令牌至少 24 个字符");
        }
        String normalizedMode = MODE_LOCAL_AND_PUSH.equals(mode) ? MODE_LOCAL_AND_PUSH : MODE_REMOTE_SILENT;
        preferences(context).edit()
                .putString("endpoint", normalizedEndpoint)
                .putString("token", token.trim())
                .putString("mode", normalizedMode)
                .apply();
    }

    private static SharedPreferences preferences(Context context) {
        return context.getSharedPreferences(FILE, Context.MODE_PRIVATE);
    }

	static String discoverAVFEndpoint() {
		try {
			NetworkInterface avf = NetworkInterface.getByName("avf_tap_fixed");
			if (avf == null || !avf.isUp()) return "";
			Enumeration<InetAddress> addresses = avf.getInetAddresses();
			while (addresses.hasMoreElements()) {
				InetAddress address = addresses.nextElement();
				if (address instanceof Inet4Address) {
					String endpoint = AVFNetworkPolicy.agentEndpoint(address.getHostAddress());
					if (!endpoint.isEmpty()) return endpoint;
				}
			}
		} catch (Exception error) {
			// VM 启动过程中接口可能短暂不存在；保留最后保存的地址作为回退。
			BridgeLog.debug("avf_endpoint_discovery_failed error=" + error.getClass().getSimpleName());
		}
		return "";
	}
}
