package javax.jmdns;
import java.net.InetAddress;
import java.io.IOException;
import java.util.ArrayList;
import java.util.List;
public final class JmDNS {
    public static final List<JmDNS> created=new ArrayList<>();
    public static String failingHost="";
    public String host;
    public boolean closed;
    public ServiceInfo service;
    public static JmDNS create(InetAddress address,String name) throws IOException {
        JmDNS dns=new JmDNS();dns.host=address.getHostAddress();created.add(dns);return dns;
    }
    public void registerService(ServiceInfo info) throws IOException {
        if(host.equals(failingHost))throw new IOException("simulated registration failure");service=info;
    }
    public void close() throws IOException { closed=true; }
}
