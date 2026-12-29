package com.airsim.phonecontrol;

/** Whitelisted, non-audio evidence from the privileged helper for local TXT diagnostics. */
final class PCMHealthEvidence {
    private static final java.util.regex.Pattern FIELD = java.util.regex.Pattern.compile(
        "\"(event|result|error_phase|error_code|error_class|downlink_bytes|downlink_peak|uplink_bytes|uplink_peak|uplink_nonzero_frames|downlink_nonzero_frames|hint|rebuilds|rebinds|capability_query|tx_route|rx_route|tx_format|route_kind|capture_route|capture_silenced|profile|capture_rate|playback_rate|playback_channels)\"\\s*:\\s*(?:\"([A-Za-z0-9_.$]{1,64})\"|(\\d{1,18}))");
    private static final java.util.Set<String> EVENTS = java.util.Set.of("bridge_listening", "audio_initializing", "audio_initialized",
        "client_ready", "pcm_stats", "voice_tx_route_verified", "voice_tx_route_unverified", "voice_tx_recovery",
        "session_error", "uplink_error", "downlink_error", "client_closed", "audio_capabilities", "voice_tx_route_observed", "capture_route_observed", "audio_profile", "handsfree", "adaptive_path");
    private String event = "waiting";
    private boolean initialized, routeVerified, sessionOpen, duplex;
    private long downBytes, downPeak, upBytes, upPeak;
    private long upNonzero = -1, upSignalAt, txRebuilds, txRebinds;
    private String txRecovery = "none", txReason = "none";
    private String failureEvent = "none", failurePhase = "unknown", failureCode = "unknown", failureClass = "unknown";
    private int failures;
    private String capabilityQuery = "unknown", txRoute = "unknown", rxRoute = "unknown", txFormat = "unknown";
    private String observedRoute = "unknown";
    private String handsfree = "off";
    private String rxRate = "unknown", txRate = "unknown", txChannels = "unknown";
    private String captureRoute = "unknown", captureSilenced = "unknown", profile = "unknown";
    private final java.util.function.LongSupplier clock;
    private long readyAt, statsAt, downAdvancedAt, upAdvancedAt;
    private boolean hasStats;
    private int pathID, lostPath;
    private boolean pathFailed;
    private long pathSince, startDownSignal, startUpSignal, downNonzero = -1;
    private long lastDownActivity, lastUpActivity;
    private int advancingWindows, downSignalWindows, upSignalWindows;
    private void restartPathEvidence() {
        pathSince = clock.getAsLong();
        startDownSignal = startUpSignal = -1;
        lastDownActivity = lastUpActivity = 0;
        advancingWindows = downSignalWindows = upSignalWindows = 0;
    }

    private String pathStatus(long now) {
        if (!initialized || pathID == 0) return "none";
        if (pathFailed) return "failed";
        boolean fresh = hasStats && now - statsAt <= 3000;
        // Peaks/byte totals are cumulative and can belong to a previous route. Discard
        // the first sample after each change and measure only subsequent activity.
        if (fresh && routeVerified && advancingWindows >= 3 && now - pathSince >= 3000
                && downSignalWindows >= 2 && upSignalWindows >= 2
                && now - lastDownActivity < 4000 && now - lastUpActivity < 4000
                && !"yes".equals(captureSilenced) && !"other".equals(captureRoute)
                && startDownSignal >= 0 && startUpSignal >= 0
                && downNonzero - startDownSignal >= 3 && upNonzero - startUpSignal >= 3
                && upPeak > 1 && downPeak > 1) return "stable";
        return "probing";
    }

    PCMHealthEvidence() { this(() -> System.nanoTime() / 1_000_000L); }
    PCMHealthEvidence(java.util.function.LongSupplier clock) { this.clock = clock; }

    synchronized boolean duplexReady() { return initialized && sessionOpen && duplex && !pathFailed; }
    synchronized boolean sessionOpen() { return sessionOpen; }

    synchronized void reset() {
        sessionOpen = false;
        handsfree = "off"; event = "waiting"; clearAudio(); clearFailure();
        capabilityQuery = txRoute = rxRoute = txFormat = "unknown";
    }
    private void clearAudio() {
        initialized = false; routeVerified = false; duplex = false;
        pathID = lostPath = 0; pathFailed = false; downNonzero = -1;
        downBytes = 0; downPeak = 0; upBytes = 0; upPeak = 0;
        upNonzero = -1; upSignalAt = txRebuilds = txRebinds = 0;
        txRecovery = txReason = "none";
        observedRoute = "unknown"; hasStats = false;
        captureRoute = captureSilenced = profile = rxRate = txRate = txChannels = "unknown";
        readyAt = statsAt = downAdvancedAt = upAdvancedAt = 0;
    }
    private void clearFailure() {
        failureEvent = "none"; failurePhase = "unknown"; failureCode = "unknown"; failureClass = "unknown";
        failures = 0;
    }
    synchronized void observe(String line) {
        if (line == null || line.length() > 4096 || !line.startsWith("{")) return;
        java.util.Map<String,String> fields = new java.util.HashMap<>();
        var matcher = FIELD.matcher(line);
        while (matcher.find()) fields.put(matcher.group(1), matcher.group(2) != null ? matcher.group(2) : matcher.group(3));
        String next = fields.get("event");
        if (!EVENTS.contains(next == null ? "" : next)) return;
        // The bridge emits handsfree immediately after a valid hello (also for
        // early media). An audio error alone does not mean the client disconnected.
        if (next.equals("handsfree") || next.equals("audio_initializing") || next.equals("client_ready"))
            sessionOpen = true;
        if (next.equals("client_closed")) sessionOpen = false;
        if (next.equals("handsfree")) {
            handsfree = choice(fields.get("result"), "off", "active", "sdk", "api", "mode", "context",
                    "permission", "unsupported", "capture", "playback", "tx_route", "ended", "interrupted", "rejected");
            return;
        }
        if (next.equals("audio_capabilities")) {
            capabilityQuery = choice(fields.get("capability_query"), "ok", "unavailable");
            txRoute = choice(fields.get("tx_route"), "samsung_tag", "telephony", "missing");
            rxRoute = choice(fields.get("rx_route"), "present", "not_exposed");
            txFormat = choice(fields.get("tx_format"), "native", "conversion");
            return; // Capability discovery must not replace the live media event.
        }
        if (next.equals("audio_profile")) {
            profile = choice(fields.get("profile"), "standard", "redmi9_mtk_experimental", "adaptive_tx",
                    "call_redirect", "redirect_rx_standard_tx");
            rxRate = choice(fields.get("capture_rate"), "8000", "16000", "24000", "32000", "48000");
            txRate = choice(fields.get("playback_rate"), "8000", "16000", "24000", "32000", "44100", "48000");
            txChannels = choice(fields.get("playback_channels"), "1", "2");
            return;
        }
        if (next.equals("capture_route_observed")) {
            captureRoute = choice(fields.get("capture_route"), "telephony", "other");
            captureSilenced = choice(fields.get("capture_silenced"), "yes", "no");
            return;
        }
        if (next.equals("bridge_listening")) reset();
        if (next.equals("audio_initializing") || next.equals("audio_initialized")) clearAudio();
        event = next;
        if (next.equals("client_ready")) {
            duplex = "audio_initialized".equals(fields.get("result"));
            initialized = true; clearFailure();
            readyAt = downAdvancedAt = upAdvancedAt = clock.getAsLong();
        }
        if (next.equals("adaptive_path")) {
            long hint = number(fields, "hint", 0);
            pathID = initialized && hint > 0 && hint < 128 ? (int)hint : 0;
            pathFailed = "exhausted".equals(fields.get("result"));
            if (!pathFailed && !"selected".equals(fields.get("result"))) pathID = 0;
            // The previous writer may have exhausted its own retry budget. A newly
            // selected route must report its own outcome, independent of that failure.
            if (!pathFailed && pathID != 0) {
                txRecovery = txReason = "none";
                txRebuilds = txRebinds = 0;
            }
            routeVerified = false;
            observedRoute = "unknown";
            txRate = choice(fields.get("playback_rate"), "8000", "16000", "24000", "32000", "44100", "48000");
            txChannels = choice(fields.get("playback_channels"), "1", "2");
            restartPathEvidence();
            return;
        }
        if (next.equals("voice_tx_route_observed")) {
            observedRoute = choice(fields.get("route_kind"), "telephony", "other");
            routeVerified = "telephony".equals(observedRoute);
            restartPathEvidence();
        }
        if (next.equals("voice_tx_route_verified")) {
            if (!routeVerified) restartPathEvidence();
            routeVerified = true;
            observedRoute = "telephony";
        }
        if (next.equals("voice_tx_route_unverified")) routeVerified = false;
        if (next.equals("voice_tx_recovery")) {
            txRecovery = choice(fields.get("result"), "rebinding", "rebuilding", "exhausted", "recovered");
            txReason = choice(fields.get("error_code"), "none", "telephony_tx_route_lost",
                    "playback_create_failed", "playback_write_stalled", "playback_write_failed");
            txRebuilds = number(fields,"rebuilds",txRebuilds);
            txRebinds = number(fields,"rebinds",txRebinds);
            if ("exhausted".equals(txRecovery)) {
                // An adaptive writer may hand off to a fresh track. Only the final
                // adaptive_path result ends its duplex lease. Fixed routes have no successor.
                if (pathID > 0) lostPath = pathID;
                else pathFailed = true;
            }
            if (!txRecovery.equals("recovered")) {
                routeVerified = false;
                restartPathEvidence();
            }
        }
        if (next.endsWith("_error")) {
            initialized = false;
            failureEvent = next;
            failurePhase = label(fields.get("error_phase"));
            failureCode = label(fields.get("error_code"));
            String type = fields.getOrDefault("error_class", "");
            failureClass = type.matches("[A-Za-z_$][A-Za-z_.$]{0,48}(Exception|Error)") ? type : "unknown";
            failures = Math.min(1000, failures + 1);
        }
        if (next.equals("client_closed")) initialized = false;
        long newDown = number(fields, "downlink_bytes", downBytes);
        long newUp = number(fields, "uplink_bytes", upBytes);
        if (next.equals("pcm_stats") && initialized) {
            long idle = statsAt - upAdvancedAt;
            long previousStats = statsAt;
            statsAt = clock.getAsLong(); hasStats = true;
            if (newDown > downBytes) downAdvancedAt = statsAt;
            long nonzero = number(fields, "uplink_nonzero_frames", -1);
            long previousDownSignal = downNonzero;
            downNonzero = number(fields, "downlink_nonzero_frames", -1);
            if (pathID != 0) {
                if (!routeVerified || newUp <= upBytes || newDown <= downBytes
                        || statsAt - previousStats > 3000 || startDownSignal < 0 || startUpSignal < 0
                        || nonzero < upNonzero || downNonzero < previousDownSignal) {
                    restartPathEvidence();
                    startDownSignal = downNonzero;
                    startUpSignal = nonzero;
                } else {
                    advancingWindows++;
                    // Speech can alternate between parties. Require recent evidence in
                    // both directions, without demanding simultaneous speech.
                    if (statsAt - lastDownActivity >= 4000) downSignalWindows = 0;
                    if (statsAt - lastUpActivity >= 4000) upSignalWindows = 0;
                    if (downNonzero > previousDownSignal) {
                        lastDownActivity = statsAt;
                        downSignalWindows++;
                    }
                    if (nonzero > upNonzero) {
                        lastUpActivity = statsAt;
                        upSignalWindows++;
                    }
                }
            }
            if (newUp > upBytes) {
                if (nonzero != upNonzero || idle >= 4000) upSignalAt = statsAt;
                upAdvancedAt = statsAt;
                upNonzero = nonzero;
            }
        }
        downBytes = newDown;
        downPeak = number(fields, "downlink_peak", downPeak);
        upBytes = newUp;
        upPeak = number(fields, "uplink_peak", upPeak);
    }
    private static String choice(String value, String... allowed) {
        for (String candidate : allowed) if (candidate.equals(value)) return candidate;
        return "unknown";
    }
    private static String label(String value) {
        return value != null && value.matches("[a-z][a-z_]{0,39}") ? value : "unknown";
    }
    private static long number(java.util.Map<String,String> fields, String name, long fallback) {
        try { return Long.parseLong(fields.get(name)); }
        catch (NumberFormatException ignored) { return fallback; }
    }
    synchronized String snapshot() {
        long now = clock.getAsLong();
        // Peaks are cumulative PCM16 magnitudes. 0/1 is silence/quantization noise,
        // not evidence of audible speech. A larger peak still does not prove playback.
        String capture = downBytes == 0 ? "not_observed" : downPeak == 0 ? "all_zero"
            : downPeak == 1 ? "near_zero" : "observed";
        return "pcm_event=" + event + " pcm_initialized=" + initialized + " pcm_capture=" + capture
            + " pcm_route=" + (routeVerified ? "verified" : "unverified")
            + " pcm_down_bytes=" + downBytes + " pcm_down_peak=" + downPeak
            + " pcm_up_bytes=" + upBytes + " pcm_up_peak=" + upPeak
            + " pcm_up_silent_ms=" + (upNonzero < 0 ? -1 : Math.max(0,upAdvancedAt-upSignalAt))
            + " pcm_tx_recovery=" + txRecovery + " pcm_tx_reason=" + txReason
            + " pcm_tx_rebuilds=" + txRebuilds + " pcm_tx_rebinds=" + txRebinds
            + " pcm_failure=" + failureEvent + " pcm_error_phase=" + failurePhase
            + " pcm_error_code=" + failureCode + " pcm_error_class=" + failureClass
            + " pcm_failure_count=" + failures
            + " pcm_cap_query=" + capabilityQuery + " pcm_cap_tx=" + txRoute
            + " pcm_cap_rx=" + rxRoute + " pcm_cap_format=" + txFormat
            + " pcm_route_observed=" + observedRoute
            + " pcm_handsfree=" + handsfree
            + " pcm_rx_rate=" + rxRate + " pcm_tx_rate=" + txRate + " pcm_tx_channels=" + txChannels
            + " pcm_profile=" + profile + " pcm_capture_route=" + captureRoute + " pcm_capture_silenced=" + captureSilenced
            + " pcm_lost_path=" + (initialized ? lostPath : 0)
            + " pcm_path_id=" + (initialized ? pathID : 0) + " pcm_path_status=" + pathStatus(now)
            + " pcm_session_age_ms=" + (initialized ? Math.max(0, now - readyAt) : 0)
            + " pcm_stats_age_ms=" + (hasStats ? Math.max(0, now - statsAt) : -1)
            + " pcm_down_idle_ms=" + (initialized ? Math.max(0, now - downAdvancedAt) : 0)
            + " pcm_up_idle_ms=" + (initialized ? Math.max(0, now - upAdvancedAt) : 0);
    }
}
