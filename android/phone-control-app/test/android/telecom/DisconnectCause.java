package android.telecom;

public final class DisconnectCause {
    public static final int ERROR = 1, LOCAL = 2, REMOTE = 3;
    private final int code;
    private final String reason;
    public DisconnectCause(int code) { this(code, null); }
    public DisconnectCause(int code, String reason) { this.code = code; this.reason = reason; }
    public int getCode() { return code; }
    public String getReason() { return reason; }
    public CharSequence getDescription() { return null; }
}
