package android.telecom;

public class Call {
    public static final int STATE_DIALING = 1;
    public static final int STATE_CONNECTING = 9;
    public static final int STATE_SELECT_PHONE_ACCOUNT = 8;
    public static final int STATE_RINGING = 2;
    public static final int STATE_HOLDING = 3;
    public static final int STATE_ACTIVE = 4;
    public static final int STATE_DISCONNECTING = 10;
    public static final int STATE_DISCONNECTED = 7;

    private int state;
    private Details details;
    private final java.util.List<Callback> callbacks = new java.util.concurrent.CopyOnWriteArrayList<>();
    public abstract static class Callback {
        public void onStateChanged(Call call, int state) {}
        public void onDetailsChanged(Call call, Details details) {}
    }
    public void registerCallback(Callback callback) { callbacks.add(callback); }
    public void unregisterCallback(Callback callback) { callbacks.remove(callback); }
    public void setStateForTest(int value) {
        state = value;
        for (Callback callback : callbacks) callback.onStateChanged(this, value);
    }
    public static final class Details {
        public static final int CAPABILITY_HOLD=1;
        public int capabilities;
        public boolean can(int capability){return (capabilities&capability)==capability;}
        public static final int DIRECTION_INCOMING = 0;
        public static final int DIRECTION_OUTGOING = 1;
        private final int direction;
        private final android.net.Uri handle;
        private final PhoneAccountHandle accountHandle = null;
        private DisconnectCause disconnectCause = new DisconnectCause(0);
        public void setDisconnectForTest(DisconnectCause cause) { disconnectCause = cause; }
        Details(int direction, String number) { this.direction = direction; handle = android.net.Uri.parse(number.matches("(?i)^(sip|sips|tel):.*") ? number : "tel:" + number); }
        public int getCallDirection() { return direction; }
        public android.net.Uri getHandle() { return handle; }
        public PhoneAccountHandle getAccountHandle() { return accountHandle; }
        public DisconnectCause getDisconnectCause() { return disconnectCause; }
        public long getConnectTimeMillis() { return 0; }
    }
    public Call(int state, int direction, String number) { this.state = state; details = new Details(direction, number); }
    public void setNumberForTest(String number) { details = new Details(details.direction, number); }
    public Details getDetails() { return details; }

    public Call(int state) { this.state = state; }

    public int getState() { return state; }

    public void answer(int videoState) { setStateForTest(STATE_ACTIVE); }

    public void reject(boolean withMessage, String textMessage) { setStateForTest(STATE_DISCONNECTED); }

    public void disconnect() { setStateForTest(STATE_DISCONNECTED); }

    public int holds,unholds,merges,tones,stops;public char lastTone;
    private final java.util.List<Call> conferenceable=new java.util.ArrayList<>();
    public java.util.List<Call> getConferenceableCalls(){return conferenceable;}
    public void hold(){holds++;setStateForTest(STATE_HOLDING);}
    public void unhold(){unholds++;setStateForTest(STATE_ACTIVE);}
    public void conference(Call other){if(!conferenceable.contains(other))throw new IllegalArgumentException();merges++;}
    public void playDtmfTone(char digit) {tones++;lastTone=digit;}

    public void stopDtmfTone() {stops++;}
}
