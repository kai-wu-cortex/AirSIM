package com.airsim.phonecontrol;

import java.util.Set;
import java.util.function.Supplier;

/** Immutable validated membership, invalidated by the exact persisted record revision. */
final class PairingAuthorizationCache {
    private record Snapshot(String revision, Set<String> ids) {}
    private volatile Snapshot snapshot;

    boolean contains(String revision, String id, Supplier<Set<String>> validate) {
        Snapshot current = snapshot;
        if (current == null || !current.revision.equals(revision)) {
            synchronized (this) {
                current = snapshot;
                if (current == null || !current.revision.equals(revision)) {
                    current = new Snapshot(revision, Set.copyOf(validate.get()));
                    snapshot = current;
                }
            }
        }
        return current.ids.contains(id);
    }
}
