package com.airsim.phonecontrol;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.Base64;

/** Replay arrival times independently of the host machine's workerd throughput. */
public final class Replay {
    public static void main(String[] args) throws Exception {
        if (args.length != 6) throw new AssertionError("missing timeline");
        for (String arg : args) {
            var file = Path.of(arg);
            var name = file.getFileName().toString();
            var queue = new CloudPCMAudioQueue(true);
            var events = new ArrayDeque<>(Files.readAllLines(file));
            int received = 0, played = 0, last = -1;
            for (int ms = 0; ms < 15_000; ms++) {
                if (!events.isEmpty() && events.peek().startsWith(ms + " ")) {
                    byte[] data = Base64.getDecoder().decode(events.removeFirst().split(" ")[1]);
                    if (data.length % 320 != 0 || data.length > 1280) throw new AssertionError("framing");
                    for (int k = 0; k < data.length; k += 320) {
                        queue.offer(Arrays.copyOfRange(data, k, k + 320), ms);
                        received++;
                    }
                }
                if (ms % 20 != 0) continue;
                byte[] pcm = queue.poll(ms);
                if (pcm == null || queue.lastPollConcealed()) continue;
                int marker = (pcm[160] & 255) + 256 * (pcm[161] & 255);
                if (marker <= last || marker > ms / 20) throw new AssertionError("out of order");
                last = marker;
                played++;
            }
            if (!events.isEmpty() || played + queue.size() + queue.droppedFrames() != received)
                throw new AssertionError("lost frames");
            int minimum = switch (name) {
                case "android-21-1" -> 700;
                case "android-61-1" -> 230;
                case "android-501-4" -> 90;
                default -> 730;
            };
            if (played < minimum || queue.droppedFrames() != 0) throw new AssertionError(name);
            System.out.println(name + " received=" + received + " played=" + played
                    + " concealed=" + queue.concealedFrames() + " remaining=" + queue.size());
        }
    }
}
