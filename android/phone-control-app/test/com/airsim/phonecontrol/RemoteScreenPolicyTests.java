package com.airsim.phonecontrol;

public final class RemoteScreenPolicyTests {
    public static void main(String[] args) {
        RemoteScreenPolicy state = new RemoteScreenPolicy();
        state.added("incoming", true, true, 100);
        check(!state.request("incoming", true, 110), "no evidence of prior sleep");
        state.screenOff();
        state.screenOn(500);
        state.added("outgoing", true, false, 600);
        check(!state.request("outgoing", true, 610), "already unlocked");
        state.added("outgoing", true, true, 2600);
        check(!state.request("outgoing", true, 2700), "already lit before call");
        state.screenOff();
        state.screenOn(3000);
        state.added("incoming", true, true, 3200);
        check(!state.request("incoming", false, 3300), "no remote media");
        check(!state.request("different", true, 3300), "wrong call");
        check(state.request("incoming", true, 15000), "remote answer after ringing");
        check(state.valid("incoming", 15450), "dialer woke the screen first");
        check(!state.request("incoming", true, 15500), "no repeated requests");
        check(!state.valid("incoming", 18000), "slow worker must not put phone to sleep");
        state.added("outgoing", false, true, 20000);
        check(state.request("outgoing", true, 20100), "remote dial");
        check(!state.valid("outgoing", 20110), "still asleep");
        state.screenOn(20200);
        check(state.valid("outgoing", 20550), "wake during dial");
        state.screenOff();
        state.screenOn(20600);
        check(!state.valid("outgoing", 20650), "manual re-wake");
        for (int i = 0; i < 3; i++) {
            state.added("call", false, true, 30000);
            state.screenOn(30100);
            check(state.request("call", true, 30200), "eligible");
            if (i == 0) state.unlocked();
            if (i == 1) state.request("call", false, 30300);
            if (i == 2) state.cancel();
            check(!state.valid("call", 30650), "unlock, media loss or multiple calls");
        }
        System.out.println("RemoteScreenPolicyTests passed: locked wake, remote ownership, cancellation, one shot");
    }

    private static void check(boolean condition, String reason) {
        if (!condition) throw new AssertionError(reason);
    }
}
