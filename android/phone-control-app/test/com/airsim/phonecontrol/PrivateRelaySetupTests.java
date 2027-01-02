package com.airsim.phonecontrol;

import android.content.Context;
import java.util.Arrays;
import java.util.Base64;
import org.json.JSONObject;

/** Exercise both encrypted directions and the real stores. Only network and service startup are simulated. */
public final class PrivateRelaySetupTests {
    private static final String PHONE = "test-standalone";
    private static final String DID = "4".repeat(32);
    private static final String ORIGIN = "https://relay.example:8443";
    private static final byte[] KEY = "e".repeat(32).getBytes(java.nio.charset.StandardCharsets.US_ASCII);
    private static final String NEW_ID = "8".repeat(32);
    private static final byte[] NEW_KEY = "f".repeat(32).getBytes(java.nio.charset.StandardCharsets.US_ASCII);
    private static final byte[] SECRET = "p".repeat(32).getBytes(java.nio.charset.StandardCharsets.US_ASCII);
    private static String encode(byte[] bytes) { return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes); }

    private static JSONObject registration() throws Exception {
        return new JSONObject().put("cloud_enabled",true).put("local_mode",false)
                .put("android_agent_id",PHONE).put("android_device_name","fixture").put("android_agent_kind","standalone")
                .put("android_phone_number","fixture").put("device_id", DID).put("device_secret", "7".repeat(64))
                .put("relay_url",ORIGIN).put("bundle_id","com.example.test").put("environment","sandbox")
                .put("relay_mode","private_v1");
    }
    private static JSONObject command(String op) throws Exception {
        JSONObject result = new JSONObject().put("op",op).put("request_id","a".repeat(32));
        if (!op.equals("probe")) result.put("agent_id",PHONE).put("device_id",DID);
        if (op.equals("apply")) result.put("registration",registration()).put("e2e_key",encode(KEY));
        if (op.equals("check_replace")) result.put("e2e_key",encode(KEY));
        return result;
    }

    private static JSONObject replacement(boolean undo) throws Exception {
        JSONObject target = registration();
        if (!undo) target.put("relay_url","https://next.example").put("device_id",NEW_ID).put("device_secret","2".repeat(64));
        return command("replace").put("previous_device_id",undo ? NEW_ID : DID)
                .put("device_id",target.getString("device_id")).put("registration",target)
                .put("e2e_key",encode(undo ? KEY : NEW_KEY));
    }

    static class Fake implements PrivateRelaySetup.Endpoint {
        final Context context = new Context();
        final StandaloneAgentStore store = new StandaloneAgentStore(context);
        byte[] expectedKey = KEY;
        boolean busy, fail, blockedDuringPreflight, changeDuringPreflight;
        int preflights, writes;
        public boolean busy() { return busy; }
        public boolean confirm(JSONObject registration, JSONObject request, RelayEgressGate.Generation generation)
                throws Exception {
            preflights++;
            assert request.getString("device_id").equals(registration.getString("device_id"));
            assert request.getString("relay_mode").equals("private_v1");
            assert !request.has("e2e_key") && !request.has("relay_url") && !request.has("private_pairing");
            assert !request.has("android_agent_id") && !request.has("alert_token") && !request.has("voip_token");
            if (blockedDuringPreflight) {
                RelayEgressGate.shared.disableAndDrain(1000);
                RelayEgressGate.shared.enableAfterRestore();
            }
            if (changeDuringPreflight) store.setCloudEnabled(false);
            return !fail;
        }
        public void apply(JSONObject value) throws Exception {
            assert Arrays.equals(E2EKeyStore.forRegistration(context,value),
                    NEW_ID.equals(value.getString("device_id")) ? NEW_KEY : expectedKey) : "key must precede registration";
            writes++;
            store.saveRegistration(value.toString());
        }
        public void restored() { assert !StandaloneAgentStore.isPrivate(store.registration()); }
        JSONObject invoke(JSONObject command, byte[] secret) throws Exception {
            String id = VoWLANPairingStore.pairingID(encode(secret));
            JSONObject request = PrivateRelayWire.seal(secret,false,command);
            JSONObject response = PrivateRelaySetup.dispatch(context, PHONE, id, secret, request, this);
            JSONObject answer = PrivateRelayWire.open(secret,true,response);
            assert answer.getString("request_id").equals(command.getString("request_id"));
            assert answer.getString("op").equals(command.getString("op"));
            assert answer.getString("agent_id").equals(PHONE);
            assert !answer.has("device_secret") && !answer.has("e2e_key");
            return answer;
        }
        JSONObject run(String op) throws Exception { return invoke(command(op),SECRET); }
    }
    private interface Action { void run() throws Exception; }
    private static void rejected(Action action) {
        try { action.run(); } catch (Exception expected) { return; }
        throw new AssertionError("unexpected configuration success");
    }

    // PushDeviceIdentity.deviceID for the ordinary fixture's device_secret. Private IDs are not UUIDs.
    private static final String STANDARD = "c0b6304b-d6ce-4b3e-a515-0392c91a3aa7";

    private static JSONObject smsSync(String expected, byte[] key) throws Exception {
        return command("sync_sms").put("device_id", STANDARD)
                .put("device_secret", registration().getString("device_secret")).put("relay_url", ORIGIN)
                .put("expected_kid", expected).put("e2e_key", encode(key));
    }

    private static void noSMSKey(Fake f) throws Exception {
        JSONObject status = f.store.pushStatus();
        assert !status.has("sms_key_id") && !status.has("android_agent_id");
        assert !status.has("device_secret") && !status.has("e2e_key");
    }

    private static void checkStandardSMS() throws Exception {
        Fake f = new Fake();
        String first = E2ESMSCrypto.keys(KEY).kid();
        String next = E2ESMSCrypto.keys(NEW_KEY).kid();
        JSONObject request = smsSync(first, NEW_KEY);
        VoWLANPairingStore.saveEncoded(f.context, encode(SECRET));
        noSMSKey(f);
        rejected(() -> f.invoke(request, SECRET));
        JSONObject ordinary = registration().put("relay_mode", (Object) null).put("device_id", STANDARD)
                .put("relay_url", ORIGIN + "/").put("alert_token", "cd".repeat(32));
        f.store.saveRegistration(ordinary.toString());
        noSMSKey(f);
        rejected(() -> f.invoke(request, SECRET));
        E2EKeyStore.prepareEncryptedPairing(f.context, STANDARD, ORIGIN);
        noSMSKey(f);
        rejected(() -> f.invoke(request, SECRET));
        E2EKeyStore.save(f.context, STANDARD, ORIGIN, KEY);
        f.store.setCloudEnabled(false);
        noSMSKey(f);
        rejected(() -> f.invoke(request, SECRET));
        f.store.setCloudEnabled(true);
        f.store.recordHeartbeat(f.store.registration());
        JSONObject status = f.store.pushStatus();
        assert status.getString("sms_key_id").equals(first) && status.getString("android_agent_id").equals(PHONE);
        assert !status.has("device_secret") && !status.has("e2e_key");
        assert status.getString("relay_url").equals(ORIGIN);
        String before = f.store.registration().toString();
        rejected(() -> f.invoke(request, new byte[32]));
        rejected(() -> PrivateRelaySetup.dispatch(f.context, PHONE, VoWLANPairingStore.pairingID(encode(SECRET)),
                SECRET, request, f)); // A plaintext command cannot reach the update.
        rejected(() -> f.invoke(smsSync(first, NEW_KEY).put("agent_id", "other"), SECRET));
        rejected(() -> f.invoke(smsSync(first, NEW_KEY).put("device_id", DID), SECRET));
        rejected(() -> f.invoke(smsSync(first, NEW_KEY).put("device_secret", "3".repeat(64)), SECRET));
        rejected(() -> f.invoke(smsSync(first, NEW_KEY).put("relay_url", "https://another.example"), SECRET));
        rejected(() -> f.invoke(smsSync(first, NEW_KEY).put("registration", ordinary), SECRET));
        rejected(() -> f.invoke(smsSync(first, new byte[31]), SECRET));
        rejected(() -> f.invoke(smsSync(first, NEW_KEY).put("e2e_key", encode(NEW_KEY) + "="), SECRET));
        rejected(() -> f.invoke(smsSync("bad", NEW_KEY), SECRET));
        rejected(() -> f.invoke(smsSync(next, NEW_KEY), SECRET));
        f.busy = true;
        rejected(() -> f.invoke(request, SECRET));
        f.busy = false;
        RelayEgressGate.shared.disableAndDrain(1000);
        noSMSKey(f);
        rejected(() -> f.invoke(request, SECRET));
        RelayEgressGate.shared.enableAfterRestore();
        assert Arrays.equals(E2EKeyStore.forRegistration(f.context, ordinary), KEY);
        JSONObject reply = f.invoke(request, SECRET);
        assert reply.getBoolean("configured") && reply.getString("device_id").equals(STANDARD);
        assert reply.getString("relay_url").equals(ORIGIN) && reply.getString("sms_key_id").equals(next);
        assert reply.length() == 7 && f.preflights == 0 && f.writes == 0;
        assert before.equals(f.store.registration().toString()) && f.store.lastHeartbeat() > 0;
        assert f.invoke(request, SECRET).getBoolean("configured") : "lost acknowledgement";
        assert f.invoke(smsSync(next, NEW_KEY), SECRET).getBoolean("configured");
        rejected(() -> f.invoke(smsSync(first, new byte[32]), SECRET));
        assert Arrays.equals(E2EKeyStore.forRegistration(f.context.reopen(), ordinary), NEW_KEY);
        assert f.store.pushStatus().getString("sms_key_id").equals(next);
        byte[] other = new byte[32];
        VoWLANPairingStore.saveEncoded(f.context, encode(other));
        rejected(() -> f.invoke(smsSync(next, KEY), other));
        f.store.saveRegistration(ordinary.put("alert_token", "ef".repeat(32)).toString());
        assert f.invoke(smsSync(next, KEY), SECRET).getBoolean("configured");
        assert Arrays.equals(E2EKeyStore.forRegistration(f.context, ordinary), KEY);
        // An upgraded registration without any recorded owner cannot choose between pairings.
        E2EKeyStore.save(f.context, STANDARD, ORIGIN, KEY);
        rejected(() -> f.invoke(request, SECRET));
        rejected(() -> f.invoke(request, other));
        String owner = VoWLANPairingStore.pairingID(encode(SECRET));
        E2EKeyStore.saveForPairing(f.context, STANDARD, ORIGIN, KEY, owner);
        rejected(() -> f.invoke(request, other));
        assert f.invoke(request, SECRET).getBoolean("configured");
        VoWLANPairingStore.clear(f.context);
        rejected(() -> f.invoke(smsSync(next, KEY), SECRET));
        VoWLANPairingStore.saveEncoded(f.context, encode(other));
        rejected(() -> f.invoke(smsSync(next, KEY), other)); // sole pairing is no longer the recorded owner
        assert E2EKeyStore.remove(f.context, STANDARD, ORIGIN);
        E2EKeyStore.save(f.context, STANDARD, ORIGIN, KEY);
        // Matching the mutable registration alone must not prove ownership of a legacy key.
        f.store.saveRegistration(ordinary.put("device_secret", "3".repeat(64)).toString());
        rejected(() -> f.invoke(smsSync(first, NEW_KEY).put("device_secret", "3".repeat(64)), other));
        f.store.saveRegistration(ordinary.put("device_secret", request.getString("device_secret")).toString());
        assert f.invoke(request, other).getBoolean("configured");
        VoWLANPairingStore.saveEncoded(f.context, encode(SECRET));
        f.store.saveRegistration(registration().toString());
        E2EKeyStore.save(f.context, DID, ORIGIN, NEW_KEY);
        noSMSKey(f);
        rejected(() -> f.invoke(request, SECRET));
        f.store.saveRegistration(ordinary.put("local_mode", true).put("cloud_enabled", false).toString());
        noSMSKey(f);
        rejected(() -> f.invoke(request, SECRET));
        assert Arrays.equals(E2EKeyStore.forRegistration(f.context, registration()), NEW_KEY);
    }

    private static void checkInterruptedSMS() throws Exception {
        Fake f = new Fake() {
            @Override public boolean busy() {
                // The envelope has already been authenticated when the call check runs.
                if (busy) VoWLANPairingStore.clear(context);
                else try {
                    RelayEgressGate.shared.disableAndDrain(1000);
                    RelayEgressGate.shared.enableAfterRestore();
                } catch (InterruptedException interrupted) { throw new AssertionError(interrupted); }
                return false;
            }
        };
        VoWLANPairingStore.saveEncoded(f.context, encode(SECRET));
        f.store.saveRegistration(registration().put("relay_mode", (Object) null).put("device_id", STANDARD)
                .put("alert_token", "cd".repeat(32)).toString());
        E2EKeyStore.save(f.context, STANDARD, ORIGIN, KEY);
        JSONObject request = smsSync(E2ESMSCrypto.keys(KEY).kid(), NEW_KEY);
        rejected(() -> f.invoke(request, SECRET)); // cloud mode disabled and restored during the request
        f.busy = true;
        rejected(() -> f.invoke(request, SECRET)); // pairing revoked during the request
        assert Arrays.equals(E2EKeyStore.forRegistration(f.context, f.store.registration()), KEY);
    }

    private static void checkReplacement(Fake f, byte[] otherPairing) throws Exception {
        int preflights = f.preflights;
        int writes = f.writes;
        assert f.run("check_replace").getString("relay_url").equals(ORIGIN);
        rejected(()->f.invoke(command("check_replace").put("e2e_key",encode(NEW_KEY)),SECRET));
        JSONObject noKey = command("check_replace");
        noKey.remove("e2e_key");
        rejected(()->f.invoke(noKey,SECRET));
        E2EKeyStore.remove(f.context,DID,ORIGIN);
        rejected(()->f.run("check_replace"));
        E2EKeyStore.save(f.context,DID,ORIGIN,KEY);
        rejected(()->f.invoke(command("check_replace"),otherPairing));
        rejected(()->f.invoke(replacement(false),otherPairing));
        rejected(()->f.invoke(replacement(false).put("previous_device_id","0".repeat(32)),SECRET));
        rejected(()->f.invoke(replacement(false).put("previous_device_id",NEW_ID),SECRET));
        rejected(()->f.invoke(replacement(false).put("op","apply"),SECRET));
        rejected(()->f.invoke(replacement(false).put("e2e_key",encode(KEY)),SECRET));
        JSONObject sameSecret = replacement(false);
        sameSecret.getJSONObject("registration").put("device_secret","7".repeat(64));
        rejected(()->f.invoke(sameSecret,SECRET));
        JSONObject sameURL = replacement(false);
        sameURL.getJSONObject("registration").put("relay_url",ORIGIN);
        rejected(()->f.invoke(sameURL,SECRET));
        f.busy=true; rejected(()->f.run("check_replace")); rejected(()->f.invoke(replacement(false),SECRET)); f.busy=false;
        assert f.preflights == preflights && f.writes == writes;
        f.fail=true; rejected(()->f.invoke(replacement(false),SECRET)); f.fail=false;
        assert f.store.registration().getString("device_id").equals(DID);
        assert Arrays.equals(E2EKeyStore.forRegistration(f.context,f.store.registration()), KEY);
        assert f.invoke(replacement(false),SECRET).getString("relay_url").equals("https://next.example");
        assert f.store.lastHeartbeat() == 0;
        assert E2EKeyStore.forRegistration(f.context,registration()) == null;
        assert Arrays.equals(E2EKeyStore.forRegistration(f.context,f.store.registration()), NEW_KEY);
        assert f.writes == writes+1 && f.preflights == preflights+2;
        f.fail=true;
        assert f.invoke(replacement(false),SECRET).getBoolean("configured") : "lost ACK must not re-register";
        f.fail=false;
        assert f.writes == writes+1 && f.preflights == preflights+2;
        rejected(()->f.run("apply"));
        rejected(()->f.run("restore"));
        rejected(()->f.invoke(replacement(false).put("e2e_key",encode(KEY)),SECRET));
        assert f.invoke(replacement(true),SECRET).getString("relay_url").equals(ORIGIN);
        assert f.invoke(replacement(true),SECRET).getBoolean("configured");
        assert Arrays.equals(E2EKeyStore.forRegistration(f.context,f.store.registration()), KEY);
        assert f.writes == writes+2;
    }

    public static void main(String[] args) throws Exception {
        Fake f = new Fake();
        JSONObject original = registration().put("relay_mode",(Object)null).put("device_id","before")
                .put("relay_url","https://previous.example").put("alert_token","ab".repeat(32));
        f.store.saveRegistration(original.toString());
        E2EKeyStore.save(f.context,"before","https://previous.example",new byte[32]);
        VoWLANPairingStore.saveEncoded(f.context,encode(SECRET));
        rejected(()->f.run("apply")); // Persisted pure-local restriction.
        RelayEgressGate.shared.enableAfterRestore();
        checkStandardSMS();
        checkInterruptedSMS();
        assert !f.run("probe").has("device_id");
        rejected(()->f.run("check_replace"));
        rejected(()->f.invoke(replacement(false),SECRET));
        rejected(()->f.invoke(command("apply").put("agent_id","wrong"),SECRET));
        rejected(()->f.invoke(command("apply").put("e2e_key",""),SECRET));
        rejected(()->f.invoke(command("apply"),new byte[32]));
        f.busy=true; rejected(()->f.run("apply")); f.busy=false;
        assert f.preflights==0;
        f.fail=true; rejected(()->f.run("apply")); f.fail=false;
        f.blockedDuringPreflight=true; rejected(()->f.run("apply")); f.blockedDuringPreflight=false;
        f.changeDuringPreflight=true; rejected(()->f.run("apply")); f.changeDuringPreflight=false;
        assert !f.store.cloudEnabled();
        f.store.setCloudEnabled(true);
        assert f.writes==0 && f.store.registration().getString("device_id").equals("before");
        assert E2EKeyStore.forRegistration(f.context,registration())==null;
        JSONObject oldEndpoint = f.store.registration();
        f.store.recordHeartbeat(oldEndpoint);
        assert f.store.pushStatus().getLong("last_heartbeat_ms") > 0;
        assert f.run("apply").getString("relay_url").equals(ORIGIN);
        assert f.store.lastHeartbeat()==0 : "old server heartbeat is not proof of new server readiness";
        f.store.recordHeartbeat(oldEndpoint);
        assert f.store.pushStatus().getLong("last_heartbeat_ms") == 0 : "ignore late callback from previous relay";
        f.store.recordHeartbeat(f.store.registration());
        assert f.run("apply").getBoolean("configured") : "retry after lost acknowledgment";
        assert f.store.lastHeartbeat()>0 : "same-identity retry keeps the current heartbeat";
        assert new StandaloneAgentStore(f.context.reopen()).pushStatus().getString("relay_mode").equals("private_v1");
        JSONObject moved = command("apply");
        moved.getJSONObject("registration").put("relay_url","https://moved.example");
        rejected(()->f.invoke(moved,SECRET));
        byte[] second = new byte[32];
        VoWLANPairingStore.saveEncoded(f.context,encode(second));
        rejected(()->f.invoke(command("restore"),second));
        rejected(()->f.invoke(command("apply"),second));
        checkReplacement(f,second);
        assert f.run("restore").getBoolean("configured");
        assert f.store.lastHeartbeat()==0 : "restoring requires a fresh heartbeat";
        assert f.run("restore").getBoolean("configured") : "lost restore acknowledgment";
        JSONObject previous = new StandaloneAgentStore(f.context.reopen()).registration();
        assert previous.getString("device_id").equals("before");
        assert previous.getString("alert_token").equals(original.getString("alert_token"));
        assert Arrays.equals(E2EKeyStore.forRegistration(f.context,previous),new byte[32]);
        assert E2EKeyStore.forRegistration(f.context,registration())==null;
        // Re-enable the saved QR identity with a fresh SMS key. The next
        // switch back must restore the latest ordinary device and token.
        previous.put("alert_token", "cd".repeat(32));
        f.store.saveRegistration(previous.toString());
        f.expectedKey = "r".repeat(32).getBytes(java.nio.charset.StandardCharsets.US_ASCII);
        assert f.invoke(command("apply").put("e2e_key",encode(f.expectedKey)), SECRET).getBoolean("configured");
        assert Arrays.equals(E2EKeyStore.forRegistration(f.context,registration()), f.expectedKey);
        assert f.run("restore").getBoolean("configured");
        assert f.store.registration().getString("alert_token").equals(previous.getString("alert_token"));
        assert Arrays.equals(E2EKeyStore.forRegistration(f.context,previous),new byte[32]);
        assert E2EKeyStore.forRegistration(f.context,registration())==null;
        f.store.recordHeartbeat(previous);
        f.store.saveRegistration(previous.put("android_device_name","Renamed").toString());
        assert f.store.lastHeartbeat() > 0 : "renaming should not erase heartbeat";
        f.store.setCloudEnabled(false);
        f.store.recordHeartbeat(previous);
        assert f.store.pushStatus().getLong("last_heartbeat_ms") == 0;
        f.store.setCloudEnabled(true);
        assert f.store.lastHeartbeat() == 0 : "resuming requires a new heartbeat";
        f.store.recordHeartbeat(f.store.registration());
        f.store.saveRegistration(previous.put("relay_url","https://changed.example").toString());
        assert f.store.lastHeartbeat() == 0 : "standard relay change must reset heartbeat";
        f.store.saveRegistration(original.put("local_mode",true).put("cloud_enabled",false).toString());
        rejected(()->f.run("apply"));
        assert f.store.registration().getBoolean("local_mode");
        System.out.println("PrivateRelaySetupTests passed");
    }
}
