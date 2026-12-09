package com.airsim.phonecontrol;
import android.telecom.Call;
public final class LocalCallControllerTests {
 static int checks;static void check(boolean v,String why){if(!v)throw new AssertionError(why);checks++;}
 static void refused(Runnable action){try{action.run();throw new AssertionError("action unexpectedly accepted");}catch(IllegalStateException expected){checks++;}}
 public static void main(String[] a){
  Call first=new Call(Call.STATE_ACTIVE,1,"2025550101"),second=new Call(Call.STATE_HOLDING,1,"2025550102");String x=CallRepository.add(first),y=CallRepository.add(second);
  refused(()->LocalCallController.hold(x));check(first.holds==0,"unsupported hold has no effect");
  first.getDetails().capabilities=Call.Details.CAPABILITY_HOLD;LocalCallController.hold(x);check(first.holds==1&&second.holds==0,"hold exact call only");LocalCallController.hold(x);check(first.unholds==1,"resume exact held call");
  LocalCallController.tone(x,'5',true);LocalCallController.tone(x,'5',false);check(first.lastTone=='5'&&first.tones==1&&first.stops==1&&second.tones==0,"DTMF exact call start and stop");
  refused(()->LocalCallController.tone(x,'A',true));first.setStateForTest(Call.STATE_RINGING);refused(()->LocalCallController.tone(x,'5',true));refused(()->LocalCallController.hold(x));
  refused(()->LocalCallController.merge(x,y));first.getConferenceableCalls().add(second);LocalCallController.merge(x,y);check(first.merges==1&&second.merges==0,"conference only offered Telecom pair");
  check(LocalCallController.liveIDs().get(0).equals(x),"ringing takes priority");first.setStateForTest(Call.STATE_DISCONNECTING);refused(()->LocalCallController.require(x));check(!LocalCallController.liveIDs().contains(x),"ending call omitted");CallRepository.remove(first);CallRepository.remove(second);refused(()->LocalCallController.require(y));
  System.out.println("LocalCallControllerTests passed: "+checks+" checks; fake Telecom only");
 }
}
