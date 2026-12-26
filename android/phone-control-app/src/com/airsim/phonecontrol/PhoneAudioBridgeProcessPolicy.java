package com.airsim.phonecontrol;

import java.io.File;

final class PhoneAudioBridgeProcessPolicy {
    private static final String MAIN_CLASS = "com.airsim.bridge.PhoneAudioBridge";
    private static final String LISTEN_PORT = "7580";

    private PhoneAudioBridgeProcessPolicy() {}

    static boolean isStaleBridge(int candidatePid, int ownerPid, String commandLine,
            String processEnvironment, String packageName) {
        if (candidatePid <= 0 || candidatePid == ownerPid || commandLine == null) return false;
        if (processEnvironment == null || packageName == null || packageName.isEmpty()) return false;
        String[] arguments = commandLine.split("\0", -1);
        boolean hasMainClass = false;
        boolean hasListenPort = false;
        boolean hasExpectedRoute = false;
        for (int index = 0; index < arguments.length; index++) {
            String argument = arguments[index];
            if (MAIN_CLASS.equals(argument)) hasMainClass = true;
            if ("--listen-port".equals(argument)
                    && index + 1 < arguments.length
                    && LISTEN_PORT.equals(arguments[index + 1])) {
                hasListenPort = true;
            }
            if ("--listen-host".equals(argument)
                    && index + 1 < arguments.length
                    && "127.0.0.1".equals(arguments[index + 1])) {
                hasExpectedRoute = true;
            }
            if ("--listen-interface".equals(argument)
                    && index + 1 < arguments.length
                    && "avf_tap_fixed".equals(arguments[index + 1])) {
                hasExpectedRoute = true;
            }
        }
        if (!hasMainClass || !hasListenPort || !hasExpectedRoute) return false;
        for (String entry : processEnvironment.split("\0", -1)) {
            if (!entry.startsWith("CLASSPATH=")) continue;
            File parent = new File(entry.substring("CLASSPATH=".length())).getParentFile();
            if (parent != null && parent.getName().startsWith(packageName + "-")) return true;
        }
        return false;
    }

    /**
     * Returns the inode of the listening abstract socket {@code @name} in /proc/net/unix text,
     * or -1. Line format: Num RefCount Protocol Flags Type St Inode Path; Flags 00010000 is
     * __SO_ACCEPTCON, set only on a listening socket.
     */
    static long listeningSocketInode(String procNetUnix, String name) {
        if (procNetUnix == null || name == null || name.isEmpty()) return -1;
        for (String line : procNetUnix.split("\n")) {
            String[] fields = line.trim().split("\\s+");
            if (fields.length != 8 || !fields[7].equals("@" + name)) continue;
            if (!"00010000".equals(fields[3])) continue;
            try { return Long.parseLong(fields[6]); }
            catch (NumberFormatException ignored) { return -1; }
        }
        return -1;
    }

    /** Real UID from /proc/<pid>/status text ("Uid:\treal\teffective\t..."), or -1. */
    static int statusUid(String status) {
        if (status == null) return -1;
        for (String line : status.split("\n")) {
            if (!line.startsWith("Uid:")) continue;
            String[] fields = line.substring("Uid:".length()).trim().split("\\s+");
            try { return Integer.parseInt(fields[0]); }
            catch (NumberFormatException ignored) { return -1; }
        }
        return -1;
    }

    /**
     * A supervisor may stop another process only if it holds the PCM owner socket and runs as
     * the same uid. Root and Shizuku never stop each other's supervisor.
     */
    static boolean isStaleOwner(int candidatePid, int ownerPid, int candidateUid, int ownerUid,
            Iterable<String> fdTargets, long ownerSocketInode) {
        if (candidatePid <= 0 || candidatePid == ownerPid || candidateUid != ownerUid) return false;
        if (ownerSocketInode < 0 || fdTargets == null) return false;
        String target = "socket:[" + ownerSocketInode + "]";
        for (String fd : fdTargets) {
            if (target.equals(fd)) return true;
        }
        return false;
    }
}
