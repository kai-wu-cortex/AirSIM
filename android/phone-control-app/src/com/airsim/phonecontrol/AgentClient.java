package com.airsim.phonecontrol;

import android.content.Context;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.UUID;

public final class AgentClient {
    public record ForwardResponse(int status, String payload) {}

    private final String endpoint;
    private final String token;
    private final StandaloneAgentGateway standalone;
    private final Context appContext;

    public AgentClient(Context context) {
        Context appContext = context.getApplicationContext();
        this.appContext = appContext;
        endpoint = AppConfig.endpoint(appContext);
        token = AppConfig.token(appContext);
        standalone = RuntimeMode.isStandalone(appContext) ? StandaloneAgentGateway.get(appContext) : null;
        BridgeLog.debug("agent_endpoint_selected endpoint=" + endpoint);
    }

    AgentClient(String endpoint, String token) {
        this.endpoint = endpoint;
        this.token = token;
        this.standalone = null;
        this.appContext = null;
    }

    public String status() throws Exception {
        if (standalone != null) return standalone.status();
        return request("GET", "/api/android/status", null, 5_000);
    }

    public String health() throws Exception {
        if (standalone != null) return standalone.health();
        String payload = request("GET", "/api/health", null, 5_000);
        if (!payload.matches("(?s).*\\\"product\\\"\\s*:\\s*\\\"airsim\\\".*")) {
            throw new IllegalStateException("目标不是 AirSIM Agent");
        }
        return payload;
    }

    public String pushStatus() throws Exception {
        if (standalone != null) return standalone.pushStatus();
        return request("GET", "/api/push/status", null, 5_000);
    }

    public String sendHeartbeat() throws Exception {
        return request("POST", "/api/push/heartbeat", "{}", 35_000);
    }

    public String debugSnapshot() throws Exception {
        if (standalone != null) return standalone.debugSnapshot();
        return request("GET", "/api/debug?limit=100", null, 8_000);
    }

    public String nextCommand() throws Exception {
        if (standalone != null) return "";
        org.json.JSONObject battery = appContext == null ? null : AndroidBatteryStatus.snapshot(appContext);
        ForwardResponse response = requestRaw("GET", "/api/android/commands/next?wait=25", null, 32_000,
                battery == null ? Map.of() : Map.of("X-AirSIM-Android-Battery", battery.toString()));
        if (response.status < 200 || response.status >= 300) {
            throw new IllegalStateException("Agent HTTP " + response.status + ": " + response.payload);
        }
        return response.payload;
    }

    public void sendEvent(String json) throws Exception {
        sendEvent(json, false);
    }

    void sendEvent(String json, boolean resourceUnavailable) throws Exception {
        if (standalone != null) { standalone.sendCallEvent(json, resourceUnavailable); return; }
        request("POST", "/api/android/calls/event", json, 8_000);
    }

	public void sendSMSEvent(String json) throws Exception {
		if (standalone != null) { standalone.sendSMSEvent(json); return; }
		request("POST", "/api/android/sms/event", json, 8_000);
	}

    public void sendResult(String id, boolean success, String error) throws Exception {
        if (standalone != null) return;
        request("POST", "/api/android/commands/result", WireJson.commandResult(id, success, error), 8_000);
    }

	public void sendResult(String id, boolean success, String error, int segments) throws Exception {
		if (standalone != null) return;
		request("POST", "/api/android/commands/result", WireJson.commandResult(id, success, error, segments), 8_000);
	}

    public String registerPairing(String registrationJSON) throws Exception {
        if (standalone != null) return standalone.registerPairing(registrationJSON);
        return request("POST", "/api/android/pair/register", registrationJSON, 8_000);
    }

    public PureLocalModeCoordinator.Status localModeStatus() throws Exception {
        return localModeRequest("GET", null);
    }

    public PureLocalModeCoordinator.Status setLocalMode(PureLocalModeProof.Command command) throws Exception {
        return localModeRequest("POST", PureLocalModeWire.command(command).toString());
    }

    private PureLocalModeCoordinator.Status localModeRequest(String method, String body) throws Exception {
        if (standalone != null) throw new IllegalStateException("standalone_has_no_avf");
        String nonce = UUID.randomUUID().toString();
        ForwardResponse response = requestRaw(method, "/api/android/local-mode", body, 8_000,
                Map.of("X-AirSIM-Local-Nonce", nonce));
        if (response.status < 200 || response.status >= 300) {
            throw new IllegalStateException("Agent HTTP " + response.status + ": " + response.payload);
        }
        org.json.JSONObject json = new org.json.JSONObject(response.payload);
        byte[] secret = token.getBytes(StandardCharsets.UTF_8);
        if (!PureLocalModeWire.verifyStatus(json, nonce, secret)) {
            throw new SecurityException("invalid_local_mode_status_proof");
        }
        return PureLocalModeWire.status(json);
    }

    public ForwardResponse forwardVoWLAN(String method, String path, String body) throws Exception {
        if (!VoWLANControlPolicy.allowed(method, path) || "/v1/health".equals(path)) {
            throw new IllegalArgumentException("VoWLAN route not allowed");
        }
        if (standalone != null) return standalone.forward(method, path, body);
        return requestRaw(method, path, body, "/api/sms/send".equals(path) ? 70_000
                : path.startsWith("/api/events") || path.startsWith("/api/calls/events") ? 35_000 : 8_000);
    }

    private String request(String method, String path, String body, int readTimeout) throws Exception {
        ForwardResponse response = requestRaw(method, path, body, readTimeout);
        if (response.status < 200 || response.status >= 300) {
            throw new IllegalStateException("Agent HTTP " + response.status + ": " + response.payload);
        }
        return response.payload;
    }

    private ForwardResponse requestRaw(String method, String path, String body, int readTimeout) throws Exception {
        return requestRaw(method, path, body, readTimeout, Map.of());
    }

    private ForwardResponse requestRaw(String method, String path, String body, int readTimeout,
                                       Map<String, String> additionalHeaders) throws Exception {
        long started = System.nanoTime();
        String traceID = "android-" + System.currentTimeMillis();
        int requestBytes = body == null ? 0 : body.getBytes(StandardCharsets.UTF_8).length;
        BridgeLog.debug("http_request_started method=" + method + " path=" + path + " endpoint=" + endpoint
                + " timeout_ms=" + readTimeout + " request_bytes=" + requestBytes + " trace_id=" + traceID);
        HttpURLConnection connection = null;
        try {
            connection = (HttpURLConnection) new URL(endpoint + path).openConnection();
            connection.setRequestMethod(method);
            connection.setConnectTimeout(3_000);
            connection.setReadTimeout(readTimeout);
            connection.setUseCaches(false);
            connection.setRequestProperty("Authorization", "Bearer " + token);
            connection.setRequestProperty("X-AirSIM-Trace-ID", traceID);
            for (Map.Entry<String, String> header : additionalHeaders.entrySet()) {
                connection.setRequestProperty(header.getKey(), header.getValue());
            }
            if (body != null) {
                connection.setDoOutput(true);
                connection.setRequestProperty("Content-Type", "application/json; charset=utf-8");
                try (OutputStream output = connection.getOutputStream()) {
                    output.write(body.getBytes(StandardCharsets.UTF_8));
                }
            }
            int status = connection.getResponseCode();
            String payload = "";
            if (status != 204) {
                InputStream stream = status >= 200 && status < 300 ? connection.getInputStream() : connection.getErrorStream();
                payload = read(stream);
            }
            BridgeLog.debug("http_request_finished method=" + method + " path=" + path + " status=" + status
                    + " duration_ms=" + elapsedMillis(started) + " response_bytes="
                    + payload.getBytes(StandardCharsets.UTF_8).length + " trace_id=" + traceID);
            return new ForwardResponse(status, payload);
        } catch (Exception error) {
            BridgeLog.error("http_request_failed method=" + method + " path=" + path
                    + " duration_ms=" + elapsedMillis(started) + " trace_id=" + traceID, error);
            throw error;
        } finally {
            if (connection != null) connection.disconnect();
        }
    }

    private static long elapsedMillis(long started) {
        return (System.nanoTime() - started) / 1_000_000L;
    }

    private static String read(InputStream input) throws Exception {
        if (input == null) return "";
        try (input; ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[4096];
            int count;
            while ((count = input.read(buffer)) >= 0) output.write(buffer, 0, count);
            return new String(output.toByteArray(), StandardCharsets.UTF_8);
        }
    }
}
