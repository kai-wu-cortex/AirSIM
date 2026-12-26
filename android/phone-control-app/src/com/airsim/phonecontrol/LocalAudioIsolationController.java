package com.airsim.phonecontrol;

import java.io.IOException;

/** Owns a recoverable pair of local audio settings. PCM track gain remains independent. */
final class LocalAudioIsolationController {
    interface Api extends CallOutputPolicyMute.Api {
        boolean microphoneMuted() throws Exception;
        void microphoneMuted(boolean muted) throws Exception;
        boolean streamMuted() throws Exception;
    }
    record Snapshot(boolean microphone, boolean streamMuted, int earpiece, int speaker, boolean controlsMic,
                    int streamVolume) {
        Snapshot(boolean microphone, boolean streamMuted, int earpiece, int speaker, boolean controlsMic) {
            this(microphone, streamMuted, earpiece, speaker, controlsMic, -1);
        }
        Snapshot(boolean microphone, boolean streamMuted, int earpiece, int speaker) {
            this(microphone, streamMuted, earpiece, speaker, true);
        }
        static Snapshot minimumWithMic(boolean microphone, boolean streamMuted, int streamVolume) {
            return new Snapshot(microphone, streamMuted, -1, -1, true, streamVolume);
        }
        boolean minimumWithMic() { return streamVolume >= 0; }
        Snapshot {
            boolean stream = streamVolume >= 0 && streamVolume <= 1000 && controlsMic && earpiece == -1 && speaker == -1;
            boolean sinks = streamVolume == -1 && earpiece >= 0 && earpiece <= 1000 && speaker >= 0 && speaker <= 1000;
            if (!stream && !sinks)
                throw new IllegalArgumentException("invalid isolation snapshot");
        }
    }
    interface Store {
        Snapshot read() throws Exception;
        void save(Snapshot snapshot) throws Exception;
        void clear() throws Exception;
    }
    static final class MemoryStore implements Store {
        private Snapshot snapshot;
        public Snapshot read() { return snapshot; }
        public void save(Snapshot value) { snapshot = value; }
        public void clear() { snapshot = null; }
    }

    private final Api api;
    private final CallOutputPolicyMute outputs;
    private final LocalOutputMuteController stream;
    private final Store store;
    private boolean started, originalMicrophone, restoring;
    private volatile boolean verified;
    private volatile boolean controlsMic = true;

    LocalAudioIsolationController(Api api) throws Exception { this(api, new MemoryStore()); }

    LocalAudioIsolationController(Api api, Store store) throws Exception {
        this(api, store, null);
    }

    LocalAudioIsolationController(Api api, Store store, LocalOutputMuteController.Backend volume) throws Exception {
        this.api = api;
        this.store = store;
        stream = volume == null ? null : new LocalOutputMuteController(volume,
                LocalOutputMuteController.Strategy.MINIMUM_WITH_MIC_MUTE);
        outputs = stream == null ? new CallOutputPolicyMute(api) : null;
        Snapshot saved = store.read();
        if (saved != null) {
            prepare(saved);
            restoring = true;
        }
    }

    private void prepare(Snapshot snapshot) throws IOException {
        if (snapshot.minimumWithMic() != minimumWithMic())
            throw new IOException("pending restore belongs to another audio policy");
        if (stream != null) stream.prepareMinimumWithMic(snapshot.streamMuted(), snapshot.streamVolume());
        else outputs.prepare(snapshot.streamMuted(), snapshot.earpiece(), snapshot.speaker());
        originalMicrophone = snapshot.microphone();
        controlsMic = snapshot.controlsMic();
        started = true;
    }

    boolean minimumWithMic() { return stream != null; }
    int targetMinimumVolume() { return stream == null ? -1 : stream.targetMinimumVolume(); }
    boolean verified() { return verified; }
    boolean pendingRestore() { return started; }
    boolean restoring() { return restoring; }

    boolean controlsMic() { return controlsMic; }

    String setIsolated(boolean isolate) throws Exception {
        return setIsolated(isolate, true);
    }

    String setIsolated(boolean isolate, boolean includeMic) throws Exception {
        if (!isolate) return restore();
        if (stream != null && !includeMic) throw new IOException("missing microphone policy");
        // A partially restored cycle must finish before acquiring another snapshot.
        if (restoring || (started && controlsMic != includeMic)) restore();
        if (!started) {
            controlsMic = includeMic;
            boolean microphone = controlsMic && api.microphoneMuted();
            Snapshot snapshot = stream != null
                    ? Snapshot.minimumWithMic(microphone, api.streamMuted(), stream.backend().volume())
                    : new Snapshot(microphone, api.streamMuted(), api.index(1), api.index(2), controlsMic);
            // Durable recovery must succeed BEFORE changing any system audio state.
            store.save(snapshot);
            prepare(snapshot);
        }
        verified = false;
        try {
            if (controlsMic && !api.microphoneMuted()) api.microphoneMuted(true);
            String minimum = null;
            if (stream != null) minimum = stream.setMuted(true);
            else outputs.apply();
            if (controlsMic && !api.microphoneMuted()) throw new IOException("本机麦克风静音回读失败");
            verified = true;
            if (minimum != null) return minimum + " mic_muted=true";
            return "local_audio_isolated " + (controlsMic ? "mic_muted=true" : "mic_unchanged=true")
                    + " earpiece_index=0 speaker_index=0"
                    + " framework_stream_unchanged=true acoustic_check=unavailable";
        } catch (Exception error) {
            try { restore(); }
            catch (Exception cleanup) { error.addSuppressed(cleanup); }
            throw error;
        }
    }

    private String restore() throws Exception {
        verified = false;
        if (!started) return "local_audio_isolation_unchanged";
        restoring = true;
        Exception failure = null;
        try {
            if (stream != null) stream.setMuted(false);
            else outputs.restore();
        }
        catch (Exception error) { failure = error; }
        try {
            if (controlsMic && api.microphoneMuted() != originalMicrophone) api.microphoneMuted(originalMicrophone);
            if (controlsMic && api.microphoneMuted() != originalMicrophone)
                throw new IOException("本机麦克风状态恢复回读失败");
        } catch (Exception error) {
            if (failure == null) failure = error;
            else failure.addSuppressed(error);
        }
        if (failure != null) throw failure; // Keep snapshots for disconnect/destroy retry.
        store.clear(); // A failed clear must not lose the recoverable original snapshot.
        started = false;
        restoring = false;
        return "local_audio_isolation_restored verified=true";
    }
}
