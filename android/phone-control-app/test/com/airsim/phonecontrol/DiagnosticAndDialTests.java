package com.airsim.phonecontrol;

import java.nio.file.*;

public final class DiagnosticAndDialTests {
    public static void main(String[] args) throws Exception {
        var cache = Files.createTempDirectory("airsim-export-test");
        try {
            String payload = "中文诊断😀\n".repeat(150_000);
            var first = DiagnosticExportFiles.write(cache.toFile(), payload, System.currentTimeMillis());
            check(Files.readString(first.toPath()).equals(payload), "multi-megabyte export must retain complete UTF-8 log");
            var second = DiagnosticExportFiles.write(cache.toFile(), "new snapshot", System.currentTimeMillis());
            check(!first.equals(second) && Files.readString(first.toPath()).equals(payload), "new export cannot replace previously granted snapshot");
            for (String name : new String[]{"../airsim-debug.log", "../preferences.xml", "AirSIM-../secret.txt", "anything.txt", first.getAbsolutePath()}) {
                boolean rejected = false;
                try { DiagnosticExportFiles.resolve(cache.toFile(), name); } catch (java.io.IOException expected) { rejected = true; }
                check(rejected, "must reject path: " + name);
            }
            String linkName = "AirSIM-11111111-1111-1111-1111-111111111111.txt";
            Files.createSymbolicLink(first.toPath().getParent().resolve(linkName), cache.resolve("private.txt"));
            boolean rejected = false;
            try { DiagnosticExportFiles.resolve(cache.toFile(), linkName); } catch (java.io.IOException expected) { rejected = true; }
            check(rejected, "symlink cannot escape exports");
            String copy = DiagnosticExportFiles.clipboardText(payload);
            check(copy.length() < 33 * 1024 && copy.endsWith("中文诊断😀\n"), "clipboard is bounded and keeps newest entries");
            check(DiagnosticExportFiles.clipboardText("short").equals("short"), "short copy unchanged");
            first.setLastModified(System.currentTimeMillis() - DiagnosticExportFiles.RETENTION_MS - 1000);
            DiagnosticExportFiles.write(cache.toFile(), "third", System.currentTimeMillis());
            check(!first.exists() && second.exists(), "expire old exports without deleting fresh share");
        } finally {
            try (var paths = Files.walk(cache)) {
                for (var path : paths.sorted(java.util.Comparator.reverseOrder()).toList()) Files.deleteIfExists(path);
            }
        }
        var dial = new LocalDialFeedback();
        check(dial.begin(1000) && dial.animating(), "accepted tap gives immediate progress");
        check(!dial.begin(1001), "duplicate tap does not start second call");
        dial.update(2000, false, "unknown");
        check(dial.busy(), "wait for delayed Telecom callback");
        dial.update(3000, true, "dialing");
        check(dial.animating() && dial.label().contains("等待接听"), "dialing is not connected");
        dial.update(50000, true, "dialing");
        check(dial.busy(), "observed call does not expire during ringing");
        dial.update(51000, true, "active");
        check(dial.busy() && !dial.animating() && dial.label().equals("通话中"), "answer stops spinner");
        dial.update(52000, true, "held");
        check(dial.busy(), "held call still exists");
        dial.update(53000, false, "unknown");
        check(!dial.busy() && dial.label().equals("通话已结束"), "removed call resets dial control");
        check(dial.begin(54000), "next call allowed after end");
        dial.rejected();
        check(!dial.busy() && dial.label().isEmpty(), "permission/validation failure cancels animation");
        dial.begin(60000);
        dial.update(74999, false, "unknown");
        check(dial.busy(), "no early timeout");
        dial.update(75000, false, "unknown");
        check(!dial.busy() && dial.label().contains("先确认"), "missing callback ends progress without claiming failure or retrying");
        dial.begin(80000);
        dial.update(80001, true, "ended");
        check(!dial.busy(), "immediate disconnect is terminal");
        System.out.println("DiagnosticAndDialTests passed");
    }
    private static void check(boolean condition, String message) { if (!condition) throw new AssertionError(message); }
}
