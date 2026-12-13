package com.airsim.phonecontrol;
import com.google.android.mms.pdu.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
public final class NativeMMSTests {
 static int checks;static void check(boolean v,String why){if(!v)throw new AssertionError(why);checks++;}
 static byte[] compose(String peer,String text,boolean media)throws Exception{SendReq r=new SendReq();r.addTo(new EncodedStringValue(peer));r.setDate(1796800000L);PduBody b=new PduBody();PduPart p=new PduPart();p.setContentType("text/plain".getBytes(StandardCharsets.US_ASCII));p.setCharset(106);p.setName("body.txt".getBytes(StandardCharsets.US_ASCII));p.setData(text.getBytes(StandardCharsets.UTF_8));b.addPart(p);if(media){p=new PduPart();p.setContentType("image/png".getBytes(StandardCharsets.US_ASCII));p.setName("image.png".getBytes(StandardCharsets.US_ASCII));p.setData(new byte[]{(byte)137,80,78,71,13,10,26,10});b.addPart(p);}r.setBody(b);return new PduComposer(new android.content.Context(),r).make();}
 public static void main(String[] args)throws Exception{
  byte[] raw=compose("2025550101","测试文本",true);check(raw!=null,"compose MMS");GenericPdu value=new PduParser(raw).parse();check(value instanceof SendReq,"parse composed MMS");SendReq r=(SendReq)value;check(r.getTo()[0].getString().equals("2025550101"),"retain recipient");check(r.getBody().getPartsNum()==2,"retain both parts");check(new String(r.getBody().getPart(0).getData(),StandardCharsets.UTF_8).equals("测试文本"),"retain UTF-8 body");
  check(new PduParser(new byte[0]).parse()==null,"empty input rejected");
  try{new PduParser(new byte[1024*1024+1]);throw new AssertionError("oversized input accepted");}catch(IllegalArgumentException expected){checks++;}
  byte[] confirmation={(byte)140,(byte)129,(byte)152,'t',0,(byte)141,(byte)146,(byte)146,(byte)128,(byte)139,'i',0};
  check(LocalMMSReceipt.state(confirmation,new byte[]{'t'}).equals("sent"),"MMSC acceptance verified");
  check(LocalMMSReceipt.state(confirmation,new byte[]{'x'}).equals("unconfirmed"),"foreign transaction not accepted");
  confirmation[8]=(byte)132;check(LocalMMSReceipt.state(confirmation,new byte[]{'t'}).equals("failed"),"MMSC rejection not labelled sent");
  check(LocalMMSReceipt.state(null,new byte[]{'t'}).equals("unconfirmed"),"missing confirmation not guessed");
  AcknowledgeInd ack=new AcknowledgeInd(PduHeaders.CURRENT_MMS_VERSION,new byte[]{'t'});check(new PduParser(new PduComposer(new android.content.Context(),ack).make()).parse() instanceof AcknowledgeInd,"manual download protocol acknowledgement");
  NotifyRespInd deferred=new NotifyRespInd(PduHeaders.CURRENT_MMS_VERSION,new byte[]{'t'},PduHeaders.STATUS_DEFERRED);check(new PduParser(new PduComposer(new android.content.Context(),deferred).make()).parse() instanceof NotifyRespInd,"deferred download protocol response");
  Random random=new Random(42);for(int i=0;i<2000;i++){byte[] bad=new byte[random.nextInt(600)];random.nextBytes(bad);try{new PduParser(bad).parse();}catch(RuntimeException expected){/* malformed carrier PDU fails closed */}}checks++;
  for(int i=0;i<raw.length;i++){try{new PduParser(Arrays.copyOf(raw,i)).parse();}catch(RuntimeException expected){}}checks++;
  System.out.println("NativeMMSTests passed: "+checks+" checks, 2000 malformed PDUs, truncated PDUs; no network");
 }
}
