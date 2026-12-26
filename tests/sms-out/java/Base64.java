package android.util;
public class Base64 {
    public static String encodeToString(byte[] data, int flags) {
        return java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(data);
    }
    public static byte[] decode(String data, int flags) {
        return java.util.Base64.getUrlDecoder().decode(data);
    }
}
