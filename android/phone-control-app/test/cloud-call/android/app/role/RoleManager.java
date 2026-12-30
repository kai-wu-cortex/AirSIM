package android.app.role;
public final class RoleManager {
    public static final String ROLE_DIALER = "android.app.role.DIALER";
    public boolean held = true;
    public boolean isRoleHeld(String role) { return held && ROLE_DIALER.equals(role); }
}
