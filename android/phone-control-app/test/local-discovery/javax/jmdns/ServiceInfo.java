package javax.jmdns;
import java.util.Map;
public final class ServiceInfo {
    public String name;
    public Map<String,String> txt;
    public static ServiceInfo create(String type, String name, int port, int weight, int priority, Map<String,String> txt) {
        ServiceInfo info=new ServiceInfo(); info.name=name; info.txt=Map.copyOf(txt); return info;
    }
}
