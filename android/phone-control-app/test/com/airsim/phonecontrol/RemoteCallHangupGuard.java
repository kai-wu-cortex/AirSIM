package com.airsim.phonecontrol;

/** No-op test stub; production scheduling needs Android Telecom and a real executor. */
final class RemoteCallHangupGuard {
    static final java.util.Set<String> lostCalls = java.util.concurrent.ConcurrentHashMap.newKeySet();
    private RemoteCallHangupGuard() {}
    static void ownerBound(String callID) { lostCalls.remove(callID); }
    static void ownerLost(String callID) { lostCalls.add(callID); }
    static void ownerLost(String callID, long seconds) { ownerLost(callID); }
}
