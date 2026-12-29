package android.media;
public interface AudioRouting {
    AudioDeviceInfo getRoutedDevice();
    java.util.List<AudioDeviceInfo> getRoutedDevices();
}
