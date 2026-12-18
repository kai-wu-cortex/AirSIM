package com.airsim.phonecontrol;

import org.json.JSONObject;
import java.io.File;
import java.io.FileOutputStream;
import java.io.RandomAccessFile;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.time.Instant;
import java.util.Iterator;
import java.util.UUID;
import java.util.function.Supplier;
import static java.nio.charset.StandardCharsets.UTF_8;

/** Shared across LAN and Relay. Missing final result is a terminal unknown,
 * including process death between reserving an ID and receiving SENT callbacks. */
final class SMSJournal {
    interface Sync { void directory(File dir) throws Exception; }
    record Outcome(String code, int segments) {
        static Outcome unknown() { return new Outcome("unknown", 0); }
    }

    private final File dir;
    private final Sync sync;
    SMSJournal(File dir, Sync sync) { this.dir = dir; this.sync = sync; }

    static boolean fresh(long issued, long now) {
        return issued >= now - 120 && issued <= now + 30;
    }

    private void save(File file, JSONObject state) throws Exception {
        File temp = new File(dir, "sms-out.tmp");
        try (FileOutputStream output = new FileOutputStream(temp)) {
            output.write(state.toString().getBytes(UTF_8));
            output.getFD().sync();
        }
        Files.move(temp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        sync.directory(dir);
    }

    Outcome once(String id, String digest, long issued, Supplier<Outcome> submit) throws Exception {
        if (!UUID.fromString(id).toString().equals(id)) throw new IllegalArgumentException();
        // Only the foreground host executes. Also fence overlapping processes on restart.
        synchronized (SMSJournal.class) {
            try (RandomAccessFile lock = new RandomAccessFile(new File(dir, "sms-out.lock"), "rw");
                 var held = lock.getChannel().lock()) {
                File file = new File(dir, "sms-out.json");
                JSONObject state = file.exists()
                        ? new JSONObject(new String(Files.readAllBytes(file.toPath()), UTF_8))
                        : new JSONObject().put("clock", 0).put("entries", new JSONObject());
                long now = Instant.now().getEpochSecond();
                long high = state.getLong("clock");
                if (now < high - 30 || !fresh(issued, now)) throw new IllegalStateException();
                JSONObject entries = state.getJSONObject("entries");
                if (entries.has(id)) {
                    JSONObject previous = entries.getJSONObject(id);
                    if (!previous.getString("digest").equals(digest)) throw new IllegalStateException();
                    return new Outcome(previous.getString("code"), previous.getInt("segments"));
                }
                for (Iterator<String> it = entries.keys(); it.hasNext();) {
                    if (entries.getJSONObject(it.next()).getLong("time") < now - 600) it.remove();
                }
                if (entries.length() >= 512) throw new IllegalStateException();
                state.put("clock", Math.max(now, high));
                JSONObject record = new JSONObject().put("digest", digest).put("time", issued)
                        .put("code", "unknown").put("segments", 0);
                entries.put(id, record);
                save(file, state);
                Outcome result = submit.get();
                record.put("code", result.code()).put("segments", result.segments());
                save(file, state);
                return result;
            }
        }
    }
}
