package com.airsim.phonecontrol;

import java.util.Objects;

/** Default network callbacks run serially. A late loss from Wi-Fi must not invalidate cellular. */
final class RelayNetworkState<T> {
    private T current;
    private boolean seen, blocked, valid, lostValidation;

    boolean available(T path) {
        if (Objects.equals(current, path)) return false;
        boolean changed = seen;
        seen = true;
        current = path;
        blocked = valid = lostValidation = false;
        return changed;
    }

    boolean lost(T path) {
        if (!Objects.equals(current, path)) return false;
        current = null;
        return true;
    }

    boolean blocked(T path, boolean value) {
        if (!Objects.equals(current, path)) return false;
        boolean restored = blocked && !value;
        blocked = value;
        return restored;
    }

    boolean validated(T path, boolean value) {
        if (!Objects.equals(current, path)) return false;
        if (valid && !value) lostValidation = true;
        boolean restored = value && lostValidation && !blocked;
        valid = value;
        if (value) lostValidation = false;
        return restored;
    }
}
