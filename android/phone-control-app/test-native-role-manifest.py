from pathlib import Path
import xml.etree.ElementTree as ET
root=Path(__file__).resolve().parents[2]
s=ET.parse(root/'android-standalone/AndroidManifest.xml').getroot();app=s.find('application');ns='{http://schemas.android.com/apk/res/android}'
def component(tag,name):
    return next(x for x in app.findall(tag) if x.get(ns+'name')=='com.airsim.phonecontrol.'+name)
def action(node,value):return any(x.get(ns+'name')==value for x in node.findall('./intent-filter/action'))
sms=component('receiver','DefaultSMSReceiver');assert sms.get(ns+'exported')=='true' and sms.get(ns+'permission')=='android.permission.BROADCAST_SMS' and action(sms,'android.provider.Telephony.SMS_DELIVER')
mms=component('receiver','DefaultMMSReceiver');assert mms.get(ns+'permission')=='android.permission.BROADCAST_WAP_PUSH' and action(mms,'android.provider.Telephony.WAP_PUSH_DELIVER') and any(x.get(ns+'mimeType')=='application/vnd.wap.mms-message' for x in mms.findall('./intent-filter/data'))
for node in [component('activity','LocalSMSActivity'),component('service','RespondViaMessageService')]:
    assert node.get(ns+'exported')=='true'
    assert {x.get(ns+'scheme') for x in node.findall('./intent-filter/data')}=={'sms','smsto','mms','mmsto'}
assert component('service','RespondViaMessageService').get(ns+'permission')=='android.permission.SEND_RESPOND_VIA_MESSAGE'
for name in ['LocalSMSResultReceiver','LocalMMSResultReceiver']:assert component('receiver',name).get(ns+'exported')=='false'
assert component('provider','MMSFileProvider').get(ns+'exported')=='false'
assert component('service','AirSIMInCallService').get(ns+'permission')=='android.permission.BIND_INCALL_SERVICE'
# Default SMS interception must not leak into the AVF bridge APK.
other=ET.parse(root/'android/phone-control-app/AndroidManifest.xml').getroot()
assert not any(x.get(ns+'name')=='android.provider.Telephony.SMS_DELIVER' for x in other.findall('.//action'))
print('Native role manifest passed: default SMS/dialer components, protected receivers, private callbacks, AVF isolation')
