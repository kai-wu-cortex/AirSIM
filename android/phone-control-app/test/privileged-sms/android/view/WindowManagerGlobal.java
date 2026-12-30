package android.view;

public final class WindowManagerGlobal {
    public static IWindowManager service;
    public static IWindowManager getWindowManagerService() { return service; }
}
