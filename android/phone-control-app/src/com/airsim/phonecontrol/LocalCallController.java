package com.airsim.phonecontrol;

import android.telecom.Call;
import java.util.*;

/** Local UI commands only. Remote Agent command vocabulary and ownership stay unchanged. */
final class LocalCallController {
  static Call require(String id) {
    Call call = CallRepository.localCall(id);
    if (call == null
        || call.getState() == Call.STATE_DISCONNECTED
        || call.getState() == Call.STATE_DISCONNECTING) throw new IllegalStateException("此通话已结束");
    return call;
  }

  static boolean can(Call call, int capability) {
    return call.getDetails() != null && call.getDetails().can(capability);
  }

  static void hold(String id) {
    Call call = require(id);
    if (call.getState() != Call.STATE_HOLDING && !can(call, Call.Details.CAPABILITY_HOLD))
      throw new IllegalStateException("运营商暂不支持保持此通话");
    if (call.getState() == Call.STATE_HOLDING) call.unhold();
    else if (call.getState() == Call.STATE_ACTIVE) call.hold();
    else throw new IllegalStateException("接通后才能保持通话");
  }

  static void merge(String id, String otherID) {
    Call call = require(id), other = require(otherID);
    if (!call.getConferenceableCalls().contains(other))
      throw new IllegalStateException("这些通话当前无法合并");
    call.conference(other);
  }

  static void tone(String id, char digit, boolean start) {
    Call call = require(id);
    if ("0123456789*#".indexOf(digit) < 0 || call.getState() != Call.STATE_ACTIVE)
      throw new IllegalStateException("接通后才能使用拨号键盘");
    if (start) call.playDtmfTone(digit);
    else call.stopDtmfTone();
  }

  static List<String> liveIDs() {
    List<String> ids = new ArrayList<>();
    for (String id : CallRepository.callIDs()) {
      int state = CallRepository.state(id);
      if (state != Call.STATE_DISCONNECTED && state != Call.STATE_DISCONNECTING) ids.add(id);
    }
    ids.sort(
        Comparator.comparingInt(
            id ->
                CallRepository.state(id) == Call.STATE_RINGING
                    ? 0
                    : CallRepository.state(id) == Call.STATE_ACTIVE ? 1 : 2));
    return ids;
  }
}
