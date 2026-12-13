package com.airsim.phonecontrol;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.UUID;

/** Private, immutable snapshots. Only explicitly shared export files can be opened. */
final class DiagnosticExportFiles {
    static final long RETENTION_MS = 24 * 60 * 60 * 1000L;
    static File write(File cache, String text, long now) throws IOException {
        File directory = new File(cache, "diagnostic-exports");
        if (!directory.isDirectory() && !directory.mkdirs()) throw new IOException("Cannot create export directory");
        File[] existing = directory.listFiles();
        if (existing != null) for (File file : existing) {
            if (validName(file.getName()) && now - file.lastModified() > RETENTION_MS) file.delete();
        }
        File file = resolve(cache, "AirSIM-" + UUID.randomUUID() + ".txt");
        try (var output = new FileOutputStream(file)) {
            output.write(text.getBytes(StandardCharsets.UTF_8));
        }
        return file;
    }
    static File resolve(File cache, String name) throws IOException {
        if (!validName(name)) throw new FileNotFoundException("Invalid export");
        File directory = new File(cache, "diagnostic-exports").getCanonicalFile();
        File candidate = new File(directory, name);
        if (java.nio.file.Files.isSymbolicLink(candidate.toPath())) throw new FileNotFoundException("Invalid export link");
        File file = candidate.getCanonicalFile();
        if (!directory.equals(file.getParentFile())) throw new FileNotFoundException("Invalid export path");
        return file;
    }
    private static boolean validName(String name) {
        return name != null && name.matches("AirSIM-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.txt");
    }
    static String clipboardText(String text) {
        int limit = 32 * 1024;
        if (text.length() <= limit) return text;
        int start = text.length() - limit;
        if (Character.isLowSurrogate(text.charAt(start))) start++;
        return "（仅复制最近日志；完整日志请使用「导出诊断」）\n" + text.substring(start);
    }
}
