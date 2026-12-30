package com.airsim.phonecontrol;

public final class TelecomRolePolicy {
    private TelecomRolePolicy() {}

    // The helper is called with su -c. Accept only our fixed package, operation and modes.
    static String appOpCommand(int user, String name, String op, int mode) {
        if (user < 0 || !"com.airsim.phonecontrol.standalone".equals(name)
                || !"android:manage_ongoing_calls".equals(op)) throw new IllegalArgumentException();
        String value = switch (mode) {
            case 0 -> "allow";
            case 1 -> "ignore";
            case 2 -> "deny";
            case 3 -> "default";
            case 4 -> "foreground";
            default -> throw new IllegalArgumentException("unknown AppOp mode");
        };
        return "cmd appops set --user " + user + " " + name + " " + op + " " + value;
    }

    public static boolean requiresCallControl(String action) {
        if (action == null) return false;
        return switch (action) {
            case "dial", "answer", "reject", "end", "dtmf" -> true;
            default -> false;
        };
    }

    public static boolean canExecuteCallCommand(boolean callControlAvailable, String action) {
        return callControlAvailable && requiresCallControl(action);
    }
}
