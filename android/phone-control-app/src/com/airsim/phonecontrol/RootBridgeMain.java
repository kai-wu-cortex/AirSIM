package com.airsim.phonecontrol;

import android.content.Context;
import android.os.Looper;
import android.os.Parcel;
import android.system.Os;

import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.BufferedWriter;
import java.io.FileInputStream;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.io.File;
import java.util.concurrent.SynchronousQueue;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

/**
 * KernelSU root process. It hosts the same ShizukuBridgeUserService protocol
 * over a token-authenticated loopback socket so the app can run PCM, audio
 * mute/snapshot and dialer-role operations without Shizuku.
 */
public final class RootBridgeMain {
    private RootBridgeMain() {}
    private enum Result { NEXT, STOP, ASYNC }
    // A second request fails immediately. Never queue an old confirmation.
    private static final ThreadPoolExecutor smsWorker = new ThreadPoolExecutor(
            0, 1, 30, TimeUnit.SECONDS, new SynchronousQueue<>(), task -> {
                Thread thread = new Thread(task, "AirSIM-Root-sms-permission");
                thread.setDaemon(true);
                return thread;
            });

    public static void main(String[] args) {
        try {
            // app_process starts on a bare main thread. ActivityThread.systemMain()
            // constructs a Handler and otherwise throws
            // "Can't create handler inside thread ... that has not called Looper.prepare()".
            if (Looper.myLooper() == null) Looper.prepareMainLooper();
            if (args.length != 5) throw new IllegalArgumentException("usage: package port token-file owner-pid owner-start");
            String packageName = args[0];
            int port = Integer.parseInt(args[1]);
            String token = readToken(args[2]);
            Context app = appContext(packageName);
            int ownerPid = Integer.parseInt(args[3]);
            String ownerStart = args[4];
            if (!ownerAlive(ownerPid, ownerStart, args[2])) throw new IllegalStateException("app owner unavailable");
            boolean smsOwner = smsOwnerMatches(app, ownerPid, args[2]);
            retireLegacyHelpers(packageName, app.getCacheDir().getAbsolutePath());
            ShizukuBridgeUserService service = new ShizukuBridgeUserService(app);
            try (ServerSocket server = new ServerSocket(port, 4, InetAddress.getLoopbackAddress())) {
                Thread ownerMonitor = new Thread(() -> {
                    try {
                        while (!server.isClosed() && ownerAlive(ownerPid, ownerStart, args[2])) Thread.sleep(500);
                    } catch (InterruptedException ignored) { Thread.currentThread().interrupt(); }
                    try { server.close(); } catch (Exception ignored) {}
                    service.shutdown();
                }, "airsim-root-owner");
                ownerMonitor.setDaemon(true);
                ownerMonitor.start();
                while (!server.isClosed()) {
                    Socket client = null;
                    try {
                        client = server.accept();
                        client.setSoTimeout(6_000);
                        Result result = handle(client, service, token, smsOwner);
                        if (result == Result.STOP) break;
                        if (result == Result.ASYNC) client = null; // SMS worker owns this socket.
                    } catch (Throwable error) {
                        // A malformed or timed-out client must not take down PCM.
                    } finally {
                        if (client != null) try { client.close(); } catch (Exception ignored) {}
                    }
                }
            } finally {
                service.shutdown();
                service.awaitShutdown();
                new File(args[2]).delete();
            }
            System.exit(0); // Binder pool threads otherwise keep this app_process alive.
        } catch (Throwable error) {
            System.err.println("root bridge failed: " + error);
            System.exit(1);
        }
    }

    private static boolean smsOwnerMatches(Context app, int pid, String lease) {
        try {
            int uid = app.getApplicationInfo().uid;
            return Os.stat(lease).st_uid == uid && Os.stat("/proc/" + pid).st_uid == uid;
        } catch (Exception unavailable) { return false; }
    }

    private static Result handle(Socket client, ShizukuBridgeUserService service, String token, boolean smsOwner)
            throws Exception {
        BufferedReader reader = new BufferedReader(new InputStreamReader(
                client.getInputStream(), StandardCharsets.UTF_8));
        BufferedWriter writer = new BufferedWriter(new OutputStreamWriter(
                client.getOutputStream(), StandardCharsets.UTF_8));
        String line = reader.readLine();
        if (line == null) return Result.NEXT;
        JSONObject request = new JSONObject(line);
        if (!RootBridgeTransport.sameToken(token, request.optString("token", ""))) {
            writer.write(new JSONObject().put("error", "unauthorized").toString());
            writer.newLine();
            writer.flush();
            return Result.NEXT;
        }
        JSONObject response = new JSONObject();
        boolean shutdown = "shutdown".equals(request.optString("op", ""));
        try {
            if ("notification_sms_mode".equals(request.optString("op", ""))) {
                if (!smsOwner || request.length() != 3 || !(request.opt("allow_confirmed") instanceof Boolean confirmed))
                    throw new IllegalArgumentException("invalid request");
                // Keep the sequential PCM supervisor available during appops.
                smsWorker.execute(() -> {
                    try (client) {
                        writer.write(new JSONObject().put("result",
                                Integer.toString(service.notificationSmsMode(confirmed))).toString());
                        writer.newLine();
                        writer.flush();
                    } catch (Exception ignored) {
                        // A closed socket signals unavailable. Never retry a write.
                    }
                });
                return Result.ASYNC;
            } else if (shutdown) {
                service.shutdown();
                response.put("result", "stopped");
            } else response.put("result", transact(service, request));
        } catch (Throwable error) {
            response.put("error", error.getClass().getSimpleName());
        }
        writer.write(response.toString());
        writer.newLine();
        writer.flush();
        return shutdown ? Result.STOP : Result.NEXT;
    }

    private static boolean ownerAlive(int pid, String start, String leasePath) {
        if (pid <= 0 || start.isEmpty() || !new File(leasePath).isFile()) return false;
        try {
            String stat = new String(Files.readAllBytes(new File("/proc/" + pid + "/stat").toPath()), StandardCharsets.UTF_8);
            return start.equals(RootHelperIdentity.startTime(stat));
        } catch (Exception ignored) { return false; }
    }

    private static void retireLegacyHelpers(String packageName, String cachePath) throws Exception {
        File[] processes = new File("/proc").listFiles();
        if (processes == null) return;
        for (File entry : processes) {
            int pid;
            String command;
            String identity;
            try {
                pid = Integer.parseInt(entry.getName());
                command = new String(Files.readAllBytes(new File(entry, "cmdline").toPath()), StandardCharsets.UTF_8);
                identity = RootHelperIdentity.startTime(new String(Files.readAllBytes(new File(entry, "stat").toPath()), StandardCharsets.UTF_8));
            } catch (NumberFormatException | java.io.IOException | SecurityException ignored) { continue; }
            if (!RootHelperIdentity.isLegacyHelper(command, packageName, cachePath) || identity.isEmpty()) continue;
            try {
                String current = RootHelperIdentity.startTime(new String(Files.readAllBytes(new File(entry, "stat").toPath()), StandardCharsets.UTF_8));
                if (!identity.equals(current)) continue;
            } catch (java.io.IOException ignored) { continue; }
            // Retire only this package/user's legacy supervisor, before PCM orphan
            // cleanup. Current owner-aware helpers and Shizuku are never selected.
            android.os.Process.killProcess(pid);
            long deadline = android.os.SystemClock.elapsedRealtime() + 2000;
            while (entry.exists() && android.os.SystemClock.elapsedRealtime() < deadline) Thread.sleep(25);
            if (entry.exists()) throw new java.io.IOException("legacy Root supervisor did not stop");
        }
    }

    private static String transact(ShizukuBridgeUserService service, JSONObject request)
            throws Exception {
        String op = request.optString("op", "");
        int code;
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(PrivilegedBridgeProtocol.DESCRIPTOR);
            switch (op) {
                case "start_bridge" -> code = PrivilegedBridgeProtocol.TRANSACTION_START_BRIDGE;
                case "status" -> code = PrivilegedBridgeProtocol.TRANSACTION_STATUS;
                case "muted" -> {
                    code = PrivilegedBridgeProtocol.TRANSACTION_SET_LOCAL_OUTPUT_MUTED;
                    data.writeInt(request.optBoolean("muted", false) ? 1 : 0);
                }
                case "output_policy" -> {
                    code = PrivilegedBridgeProtocol.TRANSACTION_SET_LOCAL_OUTPUT_POLICY;
                    data.writeInt(request.optBoolean("muted", false) ? 1 : 0);
                    data.writeString(request.optString("transport", "vowlan"));
                    data.writeString(request.getString("policy"));
                }
                case "bearer_release" -> {
                    code = PrivilegedBridgeProtocol.TRANSACTION_BEARER_RELEASE;
                    data.writeInt(request.getInt("slot"));
                    data.writeLong(request.getLong("ended_at"));
                }
                case "handsfree_permit" -> {
                    code = PrivilegedBridgeProtocol.TRANSACTION_HANDSFREE_PERMIT;
                    data.writeInt(request.getInt("port"));
                }
                case "audio_snapshot" -> code = PrivilegedBridgeProtocol.TRANSACTION_AUDIO_SNAPSHOT;
                case "renew_isolation" -> code = PrivilegedBridgeProtocol.TRANSACTION_RENEW_ISOLATION_LEASE;
                case "ensure_dialer_role" -> code = PrivilegedBridgeProtocol.TRANSACTION_ENSURE_DIALER_ROLE;
                case "send_sms" -> {
                    // Retired: SMS now uses a separate helper with App-owned sent
                    // callbacks. Do not block this PCM supervisor waiting for SMS.
                    return "error:prepare:confirmed_sms_required";
                }
                default -> throw new IllegalArgumentException("unknown operation");
            }
            if (!service.transact(code, data, reply, 0)) throw new IllegalStateException("transaction rejected");
            reply.readException();
            String result = reply.readString();
            return result == null ? "" : result;
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static String readToken(String path) throws Exception {
        try (FileInputStream input = new FileInputStream(path)) {
            byte[] bytes = new byte[256];
            int count = input.read(bytes);
            if (count <= 0) throw new IllegalStateException("empty token");
            return new String(bytes, 0, count, StandardCharsets.UTF_8).trim();
        }
    }

    static Context appContext(String packageName) throws Exception {
        Class<?> activityThread = Class.forName("android.app.ActivityThread");
        Object thread = activityThread.getMethod("currentActivityThread").invoke(null);
        if (thread == null) thread = activityThread.getMethod("systemMain").invoke(null);
        Context system = (Context) activityThread.getMethod("getSystemContext").invoke(thread);
        return system.createPackageContext(packageName, 0);
    }
}
