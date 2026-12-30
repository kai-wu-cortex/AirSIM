package com.airsim.phonecontrol;

import java.util.ArrayDeque;

/** Cloud-only 8 kHz mono PCM reserve. Clock is monotonic, never wall-clock time. */
final class CloudPCMAudioQueue {
    static final class Policy {
        final int minimum, maximum, capacity;
        final boolean adaptive;
        private Policy(int minimum, int maximum, int capacity, boolean adaptive) {
            this.minimum = minimum; this.maximum = maximum; this.capacity = capacity; this.adaptive = adaptive;
        }
        static Policy automatic() { return new Policy(4, 10, 12, true); }
        static Policy fromWire(int version, String mode, int millis) {
            if (version != 1) return automatic();
            if ("stable".equals(mode)) return new Policy(12, 36, 38, true);
            if ("manual".equals(mode) && (millis == 240 || millis == 480 || millis == 720 || millis == 960))
                return new Policy(millis / 20, millis / 20, millis / 20 + 2, false);
            return automatic();
        }
    }
    private final Policy policy;
    private final boolean playout;
    private final ArrayDeque<Frame> frames = new ArrayDeque<>();
    private int target = 4;
    private boolean primed;
    private long lastArrival = -1;
    private double jitter;
    private int stableFrames, missingFrames;
    private byte[] lastGood;
    private long dropped, underruns, concealed;

    private static final class Frame {
        final byte[] pcm;
        final long capturedAt;
        Frame(byte[] pcm, long now) { this.pcm = pcm.clone(); capturedAt = now; }
    }

    CloudPCMAudioQueue(boolean playout) { this(playout, Policy.automatic()); }
    CloudPCMAudioQueue(boolean playout, Policy policy) {
        this.playout = playout;
        this.policy = playout ? policy : Policy.automatic();
        target = this.policy.minimum;
    }
    synchronized void offer(byte[] pcm, long nowMillis) {
        if (pcm.length != 320) return;
        if (playout && lastArrival >= 0 && nowMillis >= lastArrival) {
            long delta = nowMillis - lastArrival;
            jitter += (Math.abs(delta - 20) - jitter) / 16;
            if (policy.adaptive) target = Math.max(target, Math.min(policy.maximum, policy.minimum + (int) (jitter / 20)));
            stableFrames = delta >= 15 && delta <= 25 ? stableFrames + 1 : 0;
            if (policy.adaptive && stableFrames >= 100) {
                target = Math.max(policy.minimum, target - 1);
                stableFrames = 0;
                trim(target + 2);
            }
        }
        lastArrival = nowMillis;
        frames.addLast(new Frame(pcm, nowMillis));
        trim(policy.capacity);
        if (playout && !primed && frames.size() >= target) primed = true;
    }
    synchronized byte[] poll(long nowMillis) {
        if (!playout) {
            while (!frames.isEmpty() && nowMillis - frames.peekFirst().capturedAt > 250) {
                frames.removeFirst(); dropped++;
            }
            return frames.isEmpty() ? null : frames.removeFirst().pcm;
        }
        if (!primed) return null;
        if (!frames.isEmpty()) {
            byte[] pcm = frames.removeFirst().pcm;
            if (missingFrames > 0 && lastGood != null) {
                int previous = sample(lastGood, 159) / 4;
                for (int i = 0; i < 40; i++) put(pcm, i, (previous * (40 - i) + sample(pcm, i) * i) / 40);
            }
            missingFrames = 0;
            lastGood = pcm.clone();
            return pcm;
        }
        underruns++; missingFrames++; stableFrames = 0;
        if (lastGood != null && missingFrames <= 2) {
            byte[] pcm = new byte[320];
            double gain = missingFrames == 1 ? 0.5 : 0.2;
            for (int i = 0; i < 160; i++) put(pcm, i, (int) (sample(lastGood, i) * gain * (1 - i / 320.0)));
            concealed++;
            return pcm;
        }
        if (policy.adaptive) target = Math.min(policy.maximum, target + 1);
        primed = false;
        return null;
    }
    private void trim(int maximum) {
        while (frames.size() > maximum) { frames.removeFirst(); dropped++; }
    }
    private static int sample(byte[] pcm, int index) {
        return (short) ((pcm[index * 2] & 0xff) | (pcm[index * 2 + 1] << 8));
    }
    private static void put(byte[] pcm, int index, int value) {
        pcm[index * 2] = (byte) value; pcm[index * 2 + 1] = (byte) (value >> 8);
    }
    synchronized int size() { return frames.size(); }
    synchronized int targetFrames() { return target; }
    synchronized long droppedFrames() { return dropped; }
    synchronized long underruns() { return underruns; }
    synchronized long concealedFrames() { return concealed; }
    synchronized boolean lastPollConcealed() { return missingFrames > 0; }
    synchronized void clear() {
        frames.clear(); primed = false; lastGood = null; missingFrames = 0;
        lastArrival = -1; jitter = 0; stableFrames = 0; target = policy.minimum;
    }
    static long nextTickNanos(long previous, long startedAt, long now) {
        // A 21 ms write already used the entire frame. Do not turn it into a
        // 41 ms cycle. After a full missed frame, restart without a burst.
        long next = previous + 20_000_000L;
        if (now - next >= 20_000_000L) return now + 20_000_000L;
        // Allow ordinary wakeup jitter, but never send back-to-back after a late wakeup.
        return Math.max(Math.max(next, now), startedAt + 18_000_000L);
    }
}
