package com.airsim.bridge;

import java.util.ArrayList;
import java.util.List;

/** A preference, never permission to create an endpoint. Shared by the APK and its local PCM process. */
public record AudioRoutePlan(Tx tx, int pinnedRate, boolean demote) {
    // Explicit wire values. Do not persist enum ordinals, device IDs, or AudioManager port numbers.
    public enum Tx {
        NONE(0), SAMSUNG(1), DEVICE(2), NATIVE(3), INCALL(4);
        final int id;
        Tx(int id) { this.id = id; }
    }
    private static final int[] RX = {0, 8000, 16000, 24000, 32000, 48000};

    public static int encode(Tx path, int rate, boolean demote) {
        if (path != null && path != Tx.NONE) {
            for (int i = 0; i < RX.length; i++)
                if (RX[i] == rate) return path.id | i << 4 | (demote ? 128 : 0);
        }
        return 0;
    }

    public static AudioRoutePlan decode(int hint) {
        int rx = (hint >> 4) & 7;
        if (hint > 0 && hint <= 255 && rx < RX.length) {
            for (Tx path : Tx.values())
                if (path != Tx.NONE && path.id == (hint & 15))
                    return new AudioRoutePlan(path, RX[rx], (hint & 128) != 0);
        }
        return new AudioRoutePlan(Tx.NONE, 0, false);
    }

    List<Tx> order(boolean tagged, boolean sink, boolean redmi9) {
        var choices = new ArrayList<Tx>(4);
        if (tagged && !redmi9) choices.add(Tx.SAMSUNG);
        if (sink) {
            choices.add(Tx.DEVICE);
            if (!redmi9) {
                choices.add(Tx.NATIVE);
                choices.add(Tx.INCALL);
            }
        }
        if (choices.remove(tx)) choices.add(demote ? choices.size() : 0, tx);
        return choices;
    }
}
