package com.airsim.phonecontrol;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.Locale;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import java.util.function.BooleanSupplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** A remote release (including IMS 510) alone says nothing about bearer resources. */
final class CarrierReleaseEvidence {
    private static final String REASON = "Insufficient Bearer Resource";
    private static final long WINDOW_MS = 1500;
    private static final Pattern EXPLICIT = Pattern.compile(
            "(?:^|[\\s:;,\"])" + REASON + "(?:$|[\\s.;,\"])", Pattern.CASE_INSENSITIVE);
    // Redmi / MediaTek release indication. Ignore generic IMS messages without a physical slot.
    private static final Pattern RELEASE = Pattern.compile(
            "^\\s*(\\d{9,11})\\.(\\d{3})\\d*\\s+\\d+\\s+\\d+\\s+I\\s+AT\\s*:\\s*"
            + "\\[([0-7])] AT< \\+ESIPCPI: \\d+,1,0,7,0,\"(?:[^\"\\r\\n]* )?"
            + REASON + "\"(?:\\s|$)");

    private CarrierReleaseEvidence() {}

    /** Kept by one InCallService. PCM may close before Telecom delivers DISCONNECTED. */
    static final class Scope {
        private String soleCall;
        private boolean connected, ambiguous;
        private int activeSlot = -1;

        void observe(String callId, int count, boolean activeWlan) {
            if (count == 0) {
                soleCall = null;
                connected = ambiguous = false;
                activeSlot = -1;
            } else if (count != 1 || callId == null || (soleCall != null && !soleCall.equals(callId))) {
                // A second call's radio indication could still be in the time
                // window after it was removed. Don't re-arm until fully idle.
                ambiguous = true;
            } else {
                soleCall = callId;
                connected |= activeWlan;
            }
        }

        void activeSlot(String callId, int slot) {
            if (slot < 0 || callId == null || !callId.equals(soleCall)) return;
            if (activeSlot >= 0 && activeSlot != slot) ambiguous = true;
            activeSlot = slot;
        }

        /** null excludes the call. -1 permits only a direct Telecom reason. */
        Integer take(String callId, String direction, boolean remoteOrError, int slot) {
            if (ambiguous || !connected || callId == null || !callId.equals(soleCall)) return null;
            connected = false;
            if (!remoteOrError || !"outgoing".equals(direction)) return null;
            if (activeSlot >= 0 && slot >= 0 && activeSlot != slot) return null;
            // Some ROMs clear PhoneAccountHandle during release. Only reuse a
            // physical slot confirmed on this exact active call, never a default.
            return slot >= 0 ? slot : activeSlot;
        }
    }

    static boolean explicit(CharSequence text) {
        return text != null && EXPLICIT.matcher(text).find();
    }

    static boolean matches(String line, int slot, long endedAt) {
        Matcher m = RELEASE.matcher(line);
        if (!m.find() || Integer.parseInt(m.group(3)) != slot) return false;
        long at = Long.parseLong(m.group(1)) * 1000 + Long.parseLong(m.group(2));
        return at <= endedAt && at >= endedAt - WINDOW_MS;
    }

    /** Executed only in an already authorized bridge. No raw line leaves this method. */
    static boolean recentModemRelease(int slot, long endedAt) {
        long now = System.currentTimeMillis();
        if (slot < 0 || slot >= 8 || endedAt > now || endedAt < now - WINDOW_MS) return false;
        long since = endedAt - WINDOW_MS;
        String start = String.format(Locale.ROOT, "%d.%03d", since / 1000, since % 1000);
        Process process = null;
        try {
            // Fixed executable, buffer, tag and reason. Never stream, persist or export radio logs.
            process = new ProcessBuilder("/system/bin/logcat", "-b", "radio", "-v", "epoch",
                    "-t", start, "-e", "^\\[" + slot + "\\] AT< \\+ESIPCPI: .*" + REASON + "\"",
                    "-s", "AT:I").start();
            if (!process.waitFor(220, TimeUnit.MILLISECONDS) || process.exitValue() != 0) return false;
            try (BufferedReader input = new BufferedReader(
                    new InputStreamReader(process.getInputStream(), StandardCharsets.UTF_8))) {
                String line;
                while ((line = input.readLine()) != null) {
                    if (matches(line, slot, endedAt)) return true;
                }
            }
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
        } catch (Exception | LinkageError unavailable) {
            // Vendor logs are optional. Don't expose logcat output or exceptions to diagnostics.
        } finally {
            if (process != null) process.destroy();
        }
        return false;
    }

    // Start on disconnect, in parallel with audio teardown. A slow/dead Binder must not
    // hold up the next call or make us lose the original terminal event.
    static CompletableFuture<Boolean> probe(boolean explicit, int slot, long connectedAt, long endedAt,
                                             String hardware, BooleanSupplier lookup) {
        if (explicit) return CompletableFuture.completedFuture(true);
        if (slot < 0 || slot >= 8 || connectedAt <= 0 || connectedAt > endedAt - WINDOW_MS
                || hardware == null || !hardware.startsWith("mt")) return null;
        return CompletableFuture.supplyAsync(lookup::getAsBoolean);
    }

    static boolean confirmed(CompletableFuture<Boolean> probe) {
        if (probe == null) return false;
        try {
            return Boolean.TRUE.equals(probe.get(320, TimeUnit.MILLISECONDS));
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
        } catch (Exception unavailable) {
            probe.cancel(false);
        }
        return false;
    }
}
