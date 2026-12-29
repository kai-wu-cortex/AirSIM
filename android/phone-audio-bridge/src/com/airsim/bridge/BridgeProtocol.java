package com.airsim.bridge;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;

final class BridgeProtocol {
    static final int FRAME_BYTES = 320;
    static final byte[] CLIENT_HELLO = "AIRSIMPCM1\n".getBytes(StandardCharsets.US_ASCII);
    static final byte[] SERVER_READY = "AIRSIMREADY".getBytes(StandardCharsets.US_ASCII);

    private BridgeProtocol() {}

    /** A liveness probe connected and closed without speaking PCM. Not a failure. */
    static final class ProbeClosed extends IOException {
        ProbeClosed() { super("client closed before PCM handshake"); }
    }

    static void acceptHandshake(InputStream input, OutputStream output) throws IOException {
        acceptHandshake(input, output, () -> {});
    }

    interface AudioStartup { void start() throws IOException; }

    static void acceptHandshake(InputStream input, OutputStream output, AudioStartup startup) throws IOException {
        readHello(input);
        startup.start();
        writeReady(output);
    }

    /** Validate the client hello before creating AudioRecord/AudioTrack. */
    static void readHello(InputStream input) throws IOException {
        byte[] hello = new byte[CLIENT_HELLO.length];
        int offset = 0;
        while (offset < hello.length) {
            int count = input.read(hello, offset, hello.length - offset);
            if (count < 0) throw new ProbeClosed();
            if (count == 0) continue;
            offset += count;
        }
        if (!Arrays.equals(hello, CLIENT_HELLO)) {
            throw new IllegalArgumentException("invalid PCM handshake");
        }
    }

    /** Separate local-only receive path. Legacy handshake validation remains strict. */
    enum Mode { EARLY, PCM, HANDSFREE, HANDSFREE_MIXED, ADAPTIVE, ADAPTIVE_REDIRECT }

    static boolean readMediaHello(InputStream input) throws IOException {
        return readMode(input, null, 0, () -> 0L) == Mode.EARLY;
    }

    static Mode readMode(InputStream input, HandsfreePermit permit, int port,
            java.util.function.LongSupplier clock) throws IOException {
        byte[] hello = new byte[CLIENT_HELLO.length];
        int offset=0;
        while(offset<hello.length) {
            int count=input.read(hello,offset,hello.length-offset);
            if(count<0) throw new ProbeClosed();
            offset+=count;
        }
        if (Arrays.equals(hello, CLIENT_HELLO)) return Mode.PCM;
        if (Arrays.equals(hello, "AIRSIMRX01\n".getBytes(StandardCharsets.US_ASCII))) return Mode.EARLY;
        // All extended modes require an authorised, one-use local call session.
        Mode requested = switch (new String(hello, StandardCharsets.US_ASCII)) {
            case "AIRSIMAD01\n" -> Mode.ADAPTIVE;
            case "AIRSIMAD02\n" -> Mode.ADAPTIVE_REDIRECT;
            case "AIRSIMHF01\n" -> Mode.HANDSFREE;
            case "AIRSIMHF03\n" -> Mode.HANDSFREE_MIXED;
            default -> null;
        };
        if (permit != null && requested != null) {
            byte[] proof = new byte[HandsfreePermit.SIZE];
            new java.io.DataInputStream(input).readFully(proof);
            if (permit.consume(port, clock.getAsLong(), proof)) return requested;
            throw new IOException("invalid session permit");
        }
        throw new IllegalArgumentException("invalid PCM handshake");
    }

    static void writeReady(OutputStream output) throws IOException {
        output.write(SERVER_READY);
        output.flush();
    }
}
