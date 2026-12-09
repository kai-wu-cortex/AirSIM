package com.airsim.phonecontrol;

/** Presentation only: never starts, retries or hangs up a call. */
final class LocalDialFeedback {
    enum Phase { IDLE, SUBMITTING, DIALING, ACTIVE, ENDED, UNCONFIRMED }
    private Phase phase = Phase.IDLE;
    private long submittedAt;
    boolean begin(long now) {
        if (busy()) return false;
        submittedAt = now;
        phase = Phase.SUBMITTING;
        return true;
    }
    void rejected() { phase = Phase.IDLE; }
    void update(long now, boolean observed, String wireState) {
        if (!busy()) return;
        if (observed) {
            switch (wireState) {
                case "dialing": phase = Phase.DIALING; break;
                case "active", "held": phase = Phase.ACTIVE; break;
                case "ended": phase = Phase.ENDED; break;
                default: break;
            }
        } else if (phase == Phase.DIALING || phase == Phase.ACTIVE) phase = Phase.ENDED;
        if (phase == Phase.SUBMITTING && now - submittedAt >= 15_000) phase = Phase.UNCONFIRMED;
    }
    boolean busy() { return phase == Phase.SUBMITTING || phase == Phase.DIALING || phase == Phase.ACTIVE; }
    boolean animating() { return phase == Phase.SUBMITTING || phase == Phase.DIALING; }
    String label() {
        return switch (phase) {
            case IDLE -> "";
            case SUBMITTING -> "正在发起拨号…";
            case DIALING -> "正在呼叫 · 等待接听";
            case ACTIVE -> "通话中";
            case ENDED -> "通话已结束";
            case UNCONFIRMED -> "尚未收到系统通话状态，请先确认是否已拨出";
        };
    }
}
