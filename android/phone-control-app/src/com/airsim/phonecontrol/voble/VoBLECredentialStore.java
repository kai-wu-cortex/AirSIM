package com.airsim.phonecontrol.voble;

import java.util.Arrays;
import java.util.Base64;

/** The supplied backend must use Android private/encrypted preferences in production. */
public final class VoBLECredentialStore {
    public interface ProtectedBackend {
        String load(String key);
        void save(String key, String value);
        void remove(String key);
        /** Production overrides this with one atomic preferences edit. */
        default void saveWithFallback(String key, String value, String fallback) {
            if (fallback == null) remove(key + ".previous");
            else save(key + ".previous", fallback);
            if (value == null) remove(key); else save(key, value);
        }
    }

    private static final String PREFIX = "voble.peer.";
    private final ProtectedBackend backend;

    public VoBLECredentialStore(ProtectedBackend backend) {
        this.backend = backend;
    }

    /** Uses Context.MODE_PRIVATE without taking an Android dependency in the protocol layer. */
    public static VoBLECredentialStore androidPrivatePreferences(Object context) {
        if (context == null) throw new IllegalArgumentException("context is required");
        return new VoBLECredentialStore(new ReflectiveAndroidPreferences(context));
    }

    public void save(String identity, byte[] pairingKey) {
        if (identity == null || identity.isEmpty() || pairingKey == null || pairingKey.length != 32) {
            throw new IllegalArgumentException("invalid VoBLE credential");
        }
        backend.saveWithFallback(PREFIX + identity, encode(pairingKey), null);
    }

    /** Keep exactly the key the peer just proved until it proves receipt of the new key. */
    public void stageReconnect(String identity, byte[] pairingKey, byte[] provenKey) {
        if (identity == null || identity.isEmpty() || pairingKey == null || pairingKey.length != 32
                || provenKey == null || provenKey.length != 32) {
            throw new IllegalArgumentException("invalid VoBLE reconnect credential");
        }
        String active = encode(pairingKey);
        // Keep the original active-key format readable by previous app versions.
        // The anchor invalidates stale fallback metadata if an older app writes a different key.
        backend.saveWithFallback(PREFIX + identity, active, active + ":" + encode(provenKey));
    }

    public byte[] loadPrevious(String identity) {
        String active = backend.load(PREFIX + identity);
        String previous = backend.load(PREFIX + identity + ".previous");
        if (active == null || previous == null || !previous.startsWith(active + ":")) return null;
        return decode(previous.substring(active.length() + 1));
    }

    public void confirmCurrent(String identity) {
        String previous = backend.load(PREFIX + identity + ".previous");
        if (previous != null && !previous.isEmpty()) {
            backend.remove(PREFIX + identity + ".previous");
        }
    }

    private static String encode(byte[] value) {
        return Base64.getUrlEncoder().withoutPadding().encodeToString(value);
    }

    public byte[] load(String identity) {
        String encoded = backend.load(PREFIX + identity);
        if (encoded == null || encoded.isEmpty()) return null;
        return decode(encoded);
    }

    private static byte[] decode(String encoded) {
        byte[] value;
        try { value = Base64.getUrlDecoder().decode(encoded); }
        catch (IllegalArgumentException invalid) { return null; }
        if (value.length != 32) {
            Arrays.fill(value, (byte) 0);
            return null;
        }
        return value;
    }

    public boolean hasCredential(String identity) {
        byte[] value = load(identity);
        if (value == null) return false;
        Arrays.fill(value, (byte) 0);
        return true;
    }

    public void revoke(String identity) {
        backend.saveWithFallback(PREFIX + identity, null, null);
    }

    private static final class ReflectiveAndroidPreferences implements ProtectedBackend {
        private static final String FILE = "voble_credentials";
        private final Object preferences;

        ReflectiveAndroidPreferences(Object context) {
            try {
                preferences = context.getClass()
                        .getMethod("getSharedPreferences", String.class, int.class)
                        .invoke(context, FILE, 0);
            } catch (ReflectiveOperationException error) {
                throw new IllegalStateException("Android private preferences unavailable", error);
            }
        }

        @Override public String load(String key) {
            try {
                return (String) Class.forName("android.content.SharedPreferences")
                        .getMethod("getString", String.class, String.class)
                        .invoke(preferences, key, "");
            } catch (ReflectiveOperationException error) {
                throw new IllegalStateException("cannot read VoBLE credential", error);
            }
        }

        @Override public void save(String key, String value) {
            mutate("putString", new Class<?>[]{String.class, String.class}, key, value);
        }

        @Override public void remove(String key) {
            mutate("remove", new Class<?>[]{String.class}, key);
        }

        @Override public void saveWithFallback(String key, String value, String fallback) {
            try {
                Class<?> preferencesType = Class.forName("android.content.SharedPreferences");
                Class<?> editorType = Class.forName("android.content.SharedPreferences$Editor");
                Object editor = preferencesType.getMethod("edit").invoke(preferences);
                for (String entry : new String[]{key, key + ".previous"}) {
                    String content = entry.equals(key) ? value : fallback;
                    if (content == null) editorType.getMethod("remove", String.class).invoke(editor, entry);
                    else editorType.getMethod("putString", String.class, String.class).invoke(editor, entry, content);
                }
                // Pairing confirmations must not be sent before both keys are durable.
                if (!Boolean.TRUE.equals(editorType.getMethod("commit").invoke(editor))) {
                    throw new IllegalStateException("cannot persist VoBLE credential");
                }
            } catch (ReflectiveOperationException error) {
                throw new IllegalStateException("cannot update VoBLE credential", error);
            }
        }

        private void mutate(String method, Class<?>[] parameterTypes, Object... arguments) {
            try {
                Class<?> preferencesType = Class.forName("android.content.SharedPreferences");
                Class<?> editorType = Class.forName("android.content.SharedPreferences$Editor");
                Object editor = preferencesType.getMethod("edit").invoke(preferences);
                Object changed = editorType.getMethod(method, parameterTypes)
                        .invoke(editor, arguments);
                editorType.getMethod("apply").invoke(changed);
            } catch (ReflectiveOperationException error) {
                throw new IllegalStateException("cannot update VoBLE credential", error);
            }
        }
    }
}
