package com.airsim.phonecontrol;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.Locale;
import java.util.concurrent.TimeUnit;
import java.util.function.BooleanSupplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Xiaomi's extra inbox permission. The bridge only transports a confirmation bit. */
final class NotificationSmsAppOps {
    static final int OP = 10018;
    private static final String CMD = "/system/bin/cmd";
    private static final Pattern ENTRY = Pattern.compile(
            "(?i)(?:MIUIOP\\(" + OP + "\\)|(?:(?:android|miui):)?(?:OP_)?(?:READ_NOTIFICATION_SMS|" + OP + "))"
                    + "\\s*:\\s*(allow|ignore|deny|default|foreground)(?:\\s*;.*)?");

    private NotificationSmsAppOps() {}

    static boolean isXiaomi(String manufacturer, String brand) {
        return xiaomiName(manufacturer) || xiaomiName(brand);
    }

    private static boolean xiaomiName(String value) {
        return "xiaomi".equalsIgnoreCase(value) || "redmi".equalsIgnoreCase(value)
                || "poco".equalsIgnoreCase(value);
    }

    static int parseReply(String reply) {
        return reply != null && reply.length() == 1 && reply.charAt(0) >= '0' && reply.charAt(0) <= '4'
                ? reply.charAt(0) - '0' : -1;
    }

    static int parseMode(String text) {
        if (text == null) return -1;
        // Accept only a single explicit package record. "Uid mode" overrides the
        // package, and "No operations"/"Default mode" do not prove OEM support.
        Matcher entry = ENTRY.matcher(text.trim());
        if (!entry.matches()) return -1;
        return switch (entry.group(1).toLowerCase(Locale.ROOT)) {
            case "allow" -> 0;
            case "ignore" -> 1;
            case "deny" -> 2;
            case "default" -> 3;
            case "foreground" -> 4;
            default -> -1;
        };
    }

    interface Command {
        String run(String... args) throws IOException, InterruptedException;
    }

    static int mode(String pkg, int uid, boolean allowConfirmed, BooleanSupplier authorized) {
        return mode(pkg, uid, allowConfirmed, authorized, NotificationSmsAppOps::execute);
    }

    static int mode(String pkg, int uid, boolean allowConfirmed, BooleanSupplier authorized, Command command) {
        if (!"com.airsim.phonecontrol".equals(pkg) && !"com.airsim.phonecontrol.standalone".equals(pkg)) return -1;
        if (uid < 0 || uid % 100_000 < 10_000 || uid % 100_000 > 19_999) return -1;
        String user = Integer.toString(uid / 100_000);
        String op = Integer.toString(OP);
        String[] query = {CMD, "appops", "get", "--user", user, pkg, op};
        try {
            if (!authorized.getAsBoolean()) return -1;
            int current = parseMode(command.run(query));
            if (!allowConfirmed || (current != 1 && current != 2 && current != 4)) return current;
            if (!authorized.getAsBoolean()) return -1;
            command.run(CMD, "appops", "set", "--user", user, pkg, op, "allow");
            return authorized.getAsBoolean() ? parseMode(command.run(query)) : -1;
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
            return -1;
        } catch (IOException | RuntimeException unavailable) {
            return -1;
        }
    }

    private static String execute(String... args) throws IOException, InterruptedException {
        Process process = new ProcessBuilder(args).redirectErrorStream(true).start();
        try (InputStream input = process.getInputStream()) {
            // Wait before reading. Unexpectedly large output must time out or fail
            // closed instead of blocking in readLine() or entering the logs.
            if (!process.waitFor(1_200, TimeUnit.MILLISECONDS) || process.exitValue() != 0)
                throw new IOException("appops unavailable");
            int count = input.available();
            if (count > 4096) throw new IOException("appops output too large");
            byte[] buffer = new byte[count];
            for (int offset = 0; offset < count; ) {
                int read = input.read(buffer, offset, count - offset);
                if (read <= 0) throw new IOException("incomplete appops reply");
                offset += read;
            }
            return new String(buffer, StandardCharsets.UTF_8);
        } finally {
            if (process.isAlive()) process.destroyForcibly();
        }
    }
}
