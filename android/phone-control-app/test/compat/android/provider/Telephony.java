package android.provider;

public final class Telephony {
    public static final class Sms {
        public static String getDefaultSmsPackage(android.content.Context context) {
            return context.getPackageName();
        }
    }
}
