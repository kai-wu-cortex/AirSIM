package com.airsim.phonecontrol;

final class PrivilegedBridgeCoordinator {
    interface Transport {
        String startBridge() throws Exception;
        String status() throws Exception;
        String setLocalOutputMuted(boolean muted) throws Exception;
        /** Transport tag lets the privileged side choose a stream-safe policy. */
        default String setLocalOutputMuted(boolean muted, String transport) throws Exception {
            return setLocalOutputMuted(muted);
        }
        default String setLocalOutputMuted(boolean muted, String transport, String policy) throws Exception {
            if (!"minimum_nonzero_volume".equals(policy))
                throw new java.io.IOException("privileged service needs audio policy update");
            return setLocalOutputMuted(muted, transport);
        }
        default String audioSnapshot() throws Exception { throw new java.io.IOException("snapshot unsupported"); }
        default void renewIsolationLease() throws Exception {
            throw new java.io.IOException("请更新权限服务后再启用实验性本机隔离");
        }
    }

    private Transport transport;
    private volatile long connectionGeneration;

    long connectionGeneration() { return connectionGeneration; }
    private String outputPolicy = "minimum_nonzero_volume";
    private boolean desiredMuted;
    private boolean hasMuteIntent;
    private String desiredTransport = PrivilegedBridgeProtocol.TRANSPORT_VOWLAN;
    private String lastResult = "disconnected";
    private String lastBridgeStatus = "disconnected";

    synchronized void connect(Transport value) throws Exception {
        connectionGeneration++;
        transport = value;
        startBridge();
    }

    /** A live permission channel survives a PCM startup failure and can retry in place. */
    synchronized String startBridge() throws Exception {
        if (transport == null) throw new java.io.IOException("privileged transport disconnected");
        lastBridgeStatus = "starting";
        lastBridgeStatus = transport.startBridge();
        lastResult = lastBridgeStatus;
        if (hasMuteIntent) lastResult = transport.setLocalOutputMuted(desiredMuted, desiredTransport, outputPolicy);
        return lastBridgeStatus;
    }

    synchronized void disconnect() {
        connectionGeneration++;
        transport = null;
        lastResult = "disconnected";
        lastBridgeStatus = "disconnected";
    }

    synchronized void setLocalOutputMuted(boolean muted) throws Exception {
        setLocalOutputMuted(muted, desiredTransport);
    }

    synchronized void setLocalOutputMuted(boolean muted, String transportTag) throws Exception {
        desiredMuted = muted;
        hasMuteIntent = hasMuteIntent || muted;
        desiredTransport = PrivilegedBridgeProtocol.TRANSPORT_VOBLE.equals(transportTag)
                ? PrivilegedBridgeProtocol.TRANSPORT_VOBLE
                : PrivilegedBridgeProtocol.TRANSPORT_VOWLAN;
        if (transport != null && hasMuteIntent) {
            lastResult = transport.setLocalOutputMuted(muted, desiredTransport, outputPolicy);
        }
    }

    synchronized void setOutputPolicy(String policy) throws Exception {
        if (!"vendor_rx".equals(policy) && !"output_only".equals(policy) && !"isolate_local".equals(policy) && !"preserve_volume".equals(policy)
                && !"minimum_nonzero_volume".equals(policy) && !"minimum_with_mic_mute".equals(policy))
            throw new java.io.IOException("unsupported audio volume policy");
        outputPolicy = policy;
        if (transport != null && hasMuteIntent)
            lastResult = transport.setLocalOutputMuted(desiredMuted, desiredTransport, outputPolicy);
    }

    synchronized boolean desiredMuted() {
        return desiredMuted;
    }

    AudioWatchdogSnapshot audioSnapshot() throws Exception {
        Transport current;
        boolean renew;
        synchronized (this) {
            current = transport;
            renew = desiredMuted && hasMuteIntent && ("isolate_local".equals(outputPolicy)
                    || "vendor_rx".equals(outputPolicy) || "output_only".equals(outputPolicy) || "minimum_with_mic_mute".equals(outputPolicy));
        }
        if (current == null) throw new java.io.IOException("privileged transport disconnected");
        if (renew) current.renewIsolationLease();
        // A slow OEM AudioManager query must not hold the mute/restore coordinator lock.
        return AudioWatchdogSnapshot.parse(current.audioSnapshot());
    }

    synchronized void reassertLocalOutputMuted() throws Exception {
        if (!desiredMuted || !hasMuteIntent) throw new java.io.IOException("obsolete mute intent");
        if (transport == null) throw new java.io.IOException("privileged transport disconnected");
        lastResult = transport.setLocalOutputMuted(true, desiredTransport, outputPolicy);
    }

    synchronized String lastResult() {
        return lastResult;
    }

    synchronized String refreshStatus() throws Exception {
        if (transport != null) {
            try { lastBridgeStatus = transport.status(); }
            catch (Exception error) {
                lastBridgeStatus = "unavailable";
                throw error;
            }
            lastResult = lastBridgeStatus;
        }
        return lastResult;
    }

    synchronized boolean bridgeRunning() {
        return PCMBridgeStatus.isRunning(lastBridgeStatus);
    }

    synchronized boolean connected() {
        return transport != null;
    }
}
