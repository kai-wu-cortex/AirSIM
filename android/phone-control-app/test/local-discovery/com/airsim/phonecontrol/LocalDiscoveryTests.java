package com.airsim.phonecontrol;
import java.util.Map;
import java.util.List;
import javax.jmdns.JmDNS;
public final class LocalDiscoveryTests {
    private static int checks;
    private static void check(boolean ok) { if(!ok)throw new AssertionError("check "+checks);checks++; }
    public static void main(String[] args) {
        String wifi="192.168.1.4",ap="192.168.140.214";
        var ports=new DirectGatewayRoutes.Ports(7592,7593);
        var publisher=new HotspotDiscoveryPublisher();
        publisher.sync(Map.of(wifi,ports,ap,ports),"test-agent","test","test","test","standalone");
        check(JmDNS.created.size()==2);
        for(var dns:JmDNS.created) check(dns.host.equals(dns.service.txt.get("host")));
        check(!JmDNS.created.get(0).service.name.equals(JmDNS.created.get(1).service.name));
        publisher.sync(Map.of(ap,ports,wifi,ports),"test-agent","test","test","test","standalone");
        check(JmDNS.created.size()==2);
        var wifiDns=JmDNS.created.stream().filter(d->d.host.equals(wifi)).findFirst().orElseThrow();
        var apDns=JmDNS.created.stream().filter(d->d.host.equals(ap)).findFirst().orElseThrow();
        publisher.sync(Map.of(ap,ports),"test-agent","test","test","test","standalone");
        check(wifiDns.closed);check(!apDns.closed);
        publisher.sync(Map.of(wifi,ports,ap,ports),"test-agent","test","test","test","standalone");
        check(JmDNS.created.size()==3);check(!apDns.closed);
        publisher.sync(Map.of(ap,new DirectGatewayRoutes.Ports(7600,7601)),"test-agent","test","test","test","standalone");
        check(apDns.closed);check(JmDNS.created.size()==4);
        publisher.close();check(JmDNS.created.stream().allMatch(d->d.closed));
        JmDNS.failingHost=wifi;
        publisher.sync(Map.of(wifi,ports,ap,ports),"test-agent","test","test","test","standalone");
        var failed=JmDNS.created.stream().filter(d->d.host.equals(wifi)&&d.service==null).findFirst().orElseThrow();
        check(failed.closed);int count=JmDNS.created.size();
        publisher.sync(Map.of(wifi,ports,ap,ports),"test-agent","test","test","test","standalone");check(JmDNS.created.size()==count);
        android.os.SystemClock.now=30001;JmDNS.failingHost="";
        publisher.sync(Map.of(wifi,ports,ap,ports),"test-agent","test","test","test","standalone");check(JmDNS.created.size()==count+1);
        publisher.sync(Map.of(),"test-agent","test","test","test","standalone");check(JmDNS.created.stream().allMatch(d->d.closed));
        check(VoWLANListenerPlan.systemAdvertised(ap,List.of(wifi,ap),List.of("wlan0","wlan2"),List.of("wlan0")).equals(wifi));
        check(VoWLANListenerPlan.systemAdvertised(ap,List.of(ap),List.of("wlan2"),List.of()).equals(ap));
        check(VoWLANListenerPlan.systemAdvertised(ap,List.of(ap,wifi),List.of("wlan2","wlan0"),List.of("wlan0")).equals(wifi));
        check(VoWLANListenerPlan.systemAdvertised(ap,List.of("8.8.8.8",ap),List.of("wlan0","wlan2"),List.of("wlan0")).equals(ap));
        publisher.close();
        upstreamChangedWhileHotspotStayedUp();
        System.out.println("LocalDiscoveryTests: "+checks+" checks passed");
    }

    private static void upstreamChangedWhileHotspotStayedUp() {
        String router = "192.168.1.4", mobile = "192.168.43.157", ap = "192.168.140.214";
        var ports = new DirectGatewayRoutes.Ports(7592, 7593);
        var alternate = new DirectGatewayRoutes.Ports(7594, 7595);
        var names = List.of("wlan0", "wlan2");
        var upstream = List.of("wlan0");
        JmDNS.created.clear();
        try (var publisher = new HotspotDiscoveryPublisher()) {
            publisher.sync(Map.of(router, ports, ap, ports), "test-agent", "test", "test", "test", "standalone");
            var old = JmDNS.created.stream().filter(d -> d.host.equals(router)).findFirst().orElseThrow();
            var retained = JmDNS.created.stream().filter(d -> d.host.equals(ap)).findFirst().orElseThrow();
            var hosts = List.of(mobile, ap);
            check(VoWLANListenerPlan.primary(ap, mobile, hosts).equals(ap));
            check(VoWLANListenerPlan.systemAdvertised(ap, hosts, names, upstream).equals(mobile));
            publisher.sync(Map.of(mobile, alternate, ap, ports), "test-agent", "test", "test", "test", "standalone");
            check(old.closed && !retained.closed);
            check(JmDNS.created.size() == 3);
            var current = JmDNS.created.get(2);
            check(current.host.equals(mobile) && mobile.equals(current.service.txt.get("host")));
            check("7594".equals(current.service.txt.get("control_port")));
            check("7595".equals(current.service.txt.get("pcm_port")));
            check("7592".equals(retained.service.txt.get("control_port")));
            // The Standalone bridge must actually be running, even with two open listeners.
            boolean ready = VoWLANNetworkPolicy.pcmBackendReady(true, false, true, true);
            check(!VoWLANNetworkPolicy.shouldAdvertise(true, true, true, ready, true));
            ready = VoWLANNetworkPolicy.pcmBackendReady(true, true, true, false);
            check(!VoWLANNetworkPolicy.shouldAdvertise(true, true, true, ready, false));
            check(VoWLANNetworkPolicy.shouldAdvertise(true, true, true, ready, true));
            publisher.sync(Map.of(ap, ports), "test-agent", "test", "test", "test", "standalone");
            check(current.closed && !retained.closed);
        }
        check(JmDNS.created.stream().allMatch(d -> d.closed));
    }
}
