package com.airsim.bridge;

import android.media.AudioRecord;
import android.os.Build;
import android.os.Process;
import java.lang.reflect.InvocationTargetException;

/** Real capture factory; only Android's native allocation/AppOps boundary is synthetic. */
public final class CaptureAttributionBuilderTests {
    private static int checks;
    private static void check(boolean ok,String message){checks++;if(!ok)throw new AssertionError(message);}
    public static void main(String[] args)throws Exception {
        var factory=PhoneAudioBridge.class.getDeclaredMethod("createAudioRecord",int.class);
        factory.setAccessible(true);
        for(int sdk:new int[]{31,33,34,35,36,37})for(int uid:new int[]{2000,0,102000}){
            Build.VERSION.SDK_INT=sdk;Process.uid=uid;
            AudioRecord r;
            try{r=(AudioRecord)factory.invoke(null,640);}
            catch(InvocationTargetException error){throw new AssertionError("headless capture reached AppOps without valid attribution on API "+sdk+" UID "+uid,error.getCause());}
            try{
                check(AudioRecord.lastContext!=null,"privileged capture must carry a Context");
                var source=AudioRecord.lastContext.getAttributionSource();
                check(source.getUid()==uid,"capture preserves full user/profile UID");
                check((uid==0?"root":"com.android.shell").equals(source.getPackageName()),"capture owns declared package");
                check(AudioRecord.requestedSource==3&&AudioRecord.requestedRate==8000&&AudioRecord.requestedChannels==16
                        &&AudioRecord.requestedEncoding==2&&AudioRecord.requestedBuffer==640,"voice-downlink wire format or buffer changed");
            }finally{r.release();}
        }
        int builders=AudioRecord.builderCalls;
        for(int[] entry:new int[][]{{30,2000},{30,0},{29,2000},{35,10042},{35,-1}}){
            Build.VERSION.SDK_INT=entry[0];Process.uid=entry[1];
            AudioRecord r=(AudioRecord)factory.invoke(null,640);
            try{check(AudioRecord.lastContext==null,"older API or app UID must retain legacy attribution");}
            finally{r.release();}
        }
        check(AudioRecord.builderCalls==builders,"pre-31/non-privileged caller invoked API31 builder");
        Build.VERSION.SDK_INT=31;Process.uid=2000;
        SecurityException denial=new SecurityException("synthetic AppOps rejection");AudioRecord.builderFailure=denial;
        try{factory.invoke(null,640);throw new AssertionError("permission failure was hidden");}
        catch(InvocationTargetException e){check(e.getCause()==denial,"builder failure retried through un-attributed constructor");}
        finally{AudioRecord.builderFailure=null;}
        check(AudioRecord.live==0,"capture factory leaked endpoint");
        System.out.println("PASS CaptureAttributionBuilderTests checks="+checks+" (API29–37 synthetic AppOps boundary)");
    }
}
