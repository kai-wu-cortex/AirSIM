package com.airsim.phonecontrol;

import java.util.*;
import java.util.function.Consumer;

/** Read-only, call-scoped evidence. Invoked at most once/second, never by audio frame callbacks. */
final class CallDiagnosticFlow {
    enum State { WAITING, RUNNING, OK, WARNING, ERROR, SKIPPED }
    record Node(String id, String title, State state, String evidence, String previousIssue, long changedAt) {}
    record Snapshot(long sequence, String direction, String carrier, boolean ended, long elapsed, String transport, long completionOrder,
                    List<Node> nodes) {}
    record Probe(boolean privilege, boolean bridge, boolean owned, String transport, String report,
                 PCMRelayTelemetry.Sample relay, long observedAt) {
        Probe(boolean privilege, boolean bridge, boolean owned, String transport, String report, PCMRelayTelemetry.Sample relay) {
            this(privilege,bridge,owned,transport,report,relay,-1);
        }
    }
    private static final String[] TITLES = {"权限通道", "PCM 音频桥", "运营商通话", "远端媒体握手",
            "↓ 通话音频采集", "↓ 音频中转发送", "↑ 远端音频接收", "↑ 运营商音频注入", "通话结束"};
    private final LinkedHashMap<String, Session> sessions = new LinkedHashMap<>();
    private final Consumer<String> log;
    private long sequence, completionOrder;
    private static final class Session {
        long completionOrder;
        long sequence, started, endedAt, activeAt = -1, rateAt = -1, down, up, relayDown, relayGeneration = -1;
        long captureRate = -1, upstreamRate = -1, forwardRate = -1, lastSampleLog;
        long forwardAt = -1, lostAt = -1, relayUp, receiveRate = -1;
        boolean hadMedia, hadStats;
        boolean ended;
        String direction, carrier;
        String transport = "未建立远端媒体";
        CloudUplink cloud;
        Node[] nodes = new Node[TITLES.length];
    }
    // A missing send from the remote side and a stalled local AudioTrack
    // require different remediation. Track *progress*, not non-zero totals.
    private static final class CloudUplink {
        static final long STALL_MS = 4_000;
        long receivedAt = -1, receivedBytes, writtenAt = -1, writtenBytes;
        long signalAt = -1, signalFrames, dequeueAt = -1, dequeued, socketAt = -1, socketFrames;
        PCMRelayTelemetry.CloudIngress baseline;
        boolean stalled;

        void observe(PCMRelayTelemetry.Sample relay, long now) {
            var ingress = relay.ingress();
            if (ingress != null && ingress.signalFrames() >= 0 && relay.upBytes() > 0) {
                if (stalled || signalAt < 0 || signalFrames != ingress.signalFrames()) signalAt = now;
                if (stalled || dequeueAt < 0 || dequeued != ingress.dequeuedFrames()) dequeueAt = now;
                if (stalled || socketAt < 0 || socketFrames != ingress.socketFrames()) socketAt = now;
                signalFrames = ingress.signalFrames();
                dequeued = ingress.dequeuedFrames();
                socketFrames = ingress.socketFrames();
            }
            if (receivedAt < 0 || relay.upBytes() != receivedBytes) {
                receivedAt = now;
                receivedBytes = relay.upBytes();
                baseline = relay.ingress();
            }
            stalled = now - receivedAt >= STALL_MS;
            if (stalled || receivedBytes == 0) writtenAt = -1;
        }

        boolean silent(long now) { return signalAt >= 0 && now - signalAt >= STALL_MS; }
        boolean queueStalled(long now) { return dequeueAt >= 0 && now - dequeueAt >= STALL_MS; }
        boolean socketStalled(long now) { return socketAt >= 0 && now - socketAt >= STALL_MS; }

        boolean writeStalled(long up, long measurementAt) {
            if (up < 0 || receivedBytes == 0 || stalled) return false;
            if (writtenAt < 0 || up != writtenBytes) {
                writtenAt = measurementAt;
                writtenBytes = up;
            }
            return measurementAt - writtenAt >= STALL_MS;
        }

        String evidence(PCMRelayTelemetry.CloudIngress ingress, long now) {
            String summary = "云端连续 " + (now - receivedAt) / 1000 + " 秒无有效上行 PCM，累计 " + receivedBytes + " B";
            if (ingress == null || baseline == null) return summary + "；缺少 WebSocket 收包计数";
            String detail = "；当前连接收包 " + ingress.received() + "，无效 " + ingress.invalid()
                    + "，切换丢弃 " + ingress.transitionDrop();
            if (ingress.received() == baseline.received()) return summary + "；期间未收到二进制包，核对 iPhone 发送和 Relay 转发" + detail;
            if (ingress.invalid() > baseline.invalid()) return summary + "；收到无效包，检查媒体帧格式" + detail;
            if (ingress.transitionDrop() > baseline.transitionDrop()) return summary + "；切换时丢弃上行包，检查双工状态" + detail;
            return summary + "；已收到二进制包，检查音频帧处理" + detail;
        }
    }
    CallDiagnosticFlow(Consumer<String> log) { this.log = log; }

    synchronized boolean bearerReleased(String call) {
        Session s = sessions.get(call);
        if (s == null || !s.ended || s.activeAt < 0 || !"呼出".equals(s.direction)
                || s.nodes[8].state != State.OK) return false;
        node(s, 8, State.WARNING, "运营商语音资源不足，通话中断。已接通 "
                + (s.endedAt - s.activeAt) / 1000 + " 秒，可稍后重拨", s.endedAt);
        log.accept("call_flow session=" + s.sequence + " release=insufficient_bearer_resource");
        return true;
    }

    synchronized void state(String call, String direction, String carrier, long now) {
        if (call == null || call.isEmpty()) return;
        Session s = sessions.get(call);
        if (s == null) {
            s = new Session(); s.sequence = ++sequence; s.started = now;
            s.direction = "incoming".equals(direction) ? "来电" : "呼出";
            for (int i=0; i<TITLES.length; i++) s.nodes[i] = new Node(id(i), TITLES[i], State.WAITING, "尚未取得本次通话证据", "", 0);
            sessions.put(call, s);
            // Retain six recent calls without ever evicting an active call.
            while (sessions.size() > 6) {
                String oldest = null;
                for (var entry : sessions.entrySet()) if (entry.getValue().ended) { oldest = entry.getKey(); break; }
                if (oldest == null) break;
                sessions.remove(oldest);
            }
            log.accept("call_flow session="+s.sequence+" event=started");
        }
        if (s.ended) return;
        s.carrier = carrier;
        if ("active".equals(carrier)) {
            if (s.activeAt < 0) s.activeAt = now;
            node(s, 2, State.OK, "Telecom 已确认接通", now);
        } else if ("ended".equals(carrier)) {
            s.ended = true; s.endedAt = now; s.completionOrder=++completionOrder;
            if (s.activeAt < 0) node(s, 2, State.SKIPPED, "未接通即结束", now);
            for (int i=0;i<8;i++) {
                Node n=s.nodes[i];
                if (n.state == State.WAITING || n.state == State.RUNNING) {
                    boolean incomplete = i >= 3 && s.hadMedia;
                    node(s,i,incomplete ? State.WARNING : State.SKIPPED,"本次未完成验证："+n.evidence,now);
                }
            }
            node(s,8,State.OK,"Telecom 已结束；保留最后检测结果，不代表双向听音通过",now);
            log.accept("call_flow session="+s.sequence+" event=ended elapsed_ms="+(now-s.started));
        } else {
            node(s,2,State.RUNNING,"held".equals(carrier) ? "通话保持中，暂停音频速率判定" : "等待接通",now);
            resetRates(s);
        }
    }

    synchronized void sample(String call, Probe probe, long now) {
        Session s=sessions.get(call);
        if (s==null || s.ended) return;
        if(probe.relay != null) s.transport=probe.relay.transport();
        Map<String,String> f=parse(probe.report);
        boolean timedOut="timeout".equals(f.get("privileged_startup"));
        node(s,0,probe.privilege?State.OK:timedOut?State.ERROR:State.WAITING,
                probe.privilege?"特权服务已连接":"等待 Root / Shizuku 用户服务"+(timedOut?"；启动超时":""),now);
        node(s,1,probe.bridge?State.OK:State.WAITING,probe.bridge?"PCM 进程运行；不等于通话音频可用":"等待音频桥启动",now);
        if (!"active".equals(s.carrier)) return;
        // The transport can close just before the ownership flag changes.
        boolean closing = !probe.owned || (probe.relay != null && !probe.relay.active())
                || "client_closed".equals(f.get("pcm_event"));
        if (s.hadMedia && closing) {
            if (s.lostAt < 0) s.lostAt = now;
            if (now-s.lostAt < 2000) return;
        }
        if (probe.relay != null && "failed".equals(probe.relay.phase())) {
            node(s,3,State.ERROR,s.transport+" 媒体连接失败；检查握手、连接中断和桥错误",now);
            for(int i=4;i<8;i++) node(s,i,State.WAITING,"握手失败，尚未进入本次音频传输",now);
            resetRates(s); return;
        }
        if (!probe.owned || (s.hadMedia && closing)) {
            node(s,3,s.hadMedia?State.WARNING:State.WAITING,s.hadMedia?"媒体连接已中断，等待恢复":"未确认本通话的远端媒体归属；本机通话无需远端 PCM",now);
            for (int i=4;i<8;i++) node(s,i,State.WAITING,"等待本通话媒体会话",now);
            resetRates(s); return;
        }
        if(s.lostAt>=0){resetRates(s);s.lostAt=-1;}
        String failure=f.getOrDefault("pcm_failure","none"), code=f.getOrDefault("pcm_error_code","unknown");
        long age=number(f,"pcm_session_age_ms"), statsAge=number(f,"pcm_stats_age_ms");
        long observedAt=probe.observedAt<0?now:probe.observedAt;
        long measurementAt=observedAt-statsAge;
        boolean belongs=age>=0 && observedAt>=s.activeAt && age<=observedAt-s.activeAt+2000;
        var relay = probe.relay;
        boolean ready = relay != null && relay.active() && "ready".equals(relay.phase());
        long generation = relay == null ? -1 : relay.generation();
        if (generation != s.relayGeneration) {
            resetRates(s);
            s.relayGeneration = generation;
            s.hadStats = false;
        }
        if (ready && relay.ingress() != null && relay.ingress().receiveOnly()) {
            // Telecom may become active before the early-media pump is torn down.
            resetRates(s);
            node(s,3,State.RUNNING,"接通前音频仍在切换，等待双工握手",now);
            for (int i=4; i<8; i++) node(s,i,State.WAITING,"等待双工媒体会话",now);
            return;
        }
        // Transport counters are bound to this call. Keep them independent of
        // the privileged bridge's delayed (or missing) statistics.
        if (ready) {
            s.hadMedia = true;
            sampleRelay(s, relay, now);
        } else {
            s.cloud = null;
            s.forwardAt = s.forwardRate = s.receiveRate = -1;
            node(s,5,State.WAITING,"尚无本通道发送计数；不推断远端已播放",now);
            node(s,6,State.WAITING,"尚无本通道接收计数；不以补帧推断收到远端音频",now);
        }
        boolean initialized="true".equals(f.get("pcm_initialized"));
        if (!belongs || !initialized || statsAge<0 || now-measurementAt>4000) {
            boolean handshake = ready || (initialized && belongs);
            s.hadMedia |= handshake;
            node(s,3,handshake?State.OK:State.RUNNING,
                    handshake?s.transport+" · PCM 握手完成":"媒体已归属，等待本次 PCM 初始化证据",now);
            String pending = "本次统计尚未提供或已过期；不复用上次通话数据";
            node(s,4,State.WAITING,pending,now);
            if (s.cloud != null) s.cloud.writtenAt = -1;
            if (s.cloud != null && s.cloud.stalled) missingInput(s,now);
            else node(s,7,State.WAITING,pending,now);
            if (s.hadStats && !failure.equals("none") && !f.isEmpty()) {
                int target=code.equals("permission_denied")?0:
                    code.startsWith("capture_")||failure.equals("downlink_error")?4:
                    code.startsWith("playback_")||code.startsWith("telephony_tx")||failure.equals("uplink_error")?7:3;
                node(s,target,State.ERROR,"音频桥报告 "+safe(code)+" / "+safe(failure),now);
            }
            s.rateAt = s.captureRate = s.upstreamRate = -1;
            return;
        }
        s.hadMedia = s.hadStats = true;
        String hf = f.getOrDefault("pcm_handsfree","off");
        boolean mixed = "redirect_rx_standard_tx".equals(f.get("pcm_profile"));
        if (!hf.equals("off") && !hf.equals("active")) {
            String cause = switch(hf) {
                case "permission" -> "系统未授权";
                case "sdk", "api", "unsupported" -> "系统不支持";
                case "mode" -> "未进入运营商通话模式";
                case "tx_route" -> "无法绑定电话发送端口";
                default -> "端点不可用";
            };
            node(s,3,State.WARNING,s.transport+" · 虚拟免提"+cause+"，已回退 PCM",now);
        } else if (mixed)
            node(s,3,State.OK,s.transport+" · 兼容上行，系统重定向接收、普通通话端口发送，请双向听测",now);
        else if ("call_redirect".equals(f.get("pcm_profile")))
            node(s,3,State.OK,s.transport+" · 系统通话重定向已启动",now);
        else node(s,3,State.OK,s.transport+" · PCM 握手完成",now);
        if ("true".equals(f.get("output_fallback")))
            node(s,1,State.WARNING,"独立静音不可用，尝试最低非零档，本机可能有声",now);
        else if ("output_zero".equals(f.get("local_output")))
            node(s,1,State.OK,"听筒和扬声器已回读零档，实际声音需听测",now);
        long down=number(f,"pcm_down_bytes"), up=number(f,"pcm_up_bytes");
        if(s.rateAt<0 || down<s.down || up<s.up) {
            s.rateAt=measurementAt;s.down=down;s.up=up;
            s.captureRate=s.upstreamRate=-1;
        } else if(measurementAt-s.rateAt>=3000) {
            long span=measurementAt-s.rateAt;
            s.captureRate=Math.max(0,down-s.down)*1000/span;
            s.upstreamRate=Math.max(0,up-s.up)*1000/span;
            s.rateAt=measurementAt;s.down=down;s.up=up;
        }
        rateNode(s,4,s.captureRate,down,age,"桥内采集",now);
        if("yes".equals(f.get("pcm_capture_silenced"))) node(s,4,State.WARNING,"系统将下行采集静音；检查录音占用和 ROM 策略",now);
        else if("other".equals(f.get("pcm_capture_route"))) node(s,4,State.ERROR,"实际输入不是运营商音频端口，需要路由适配",now);
        // The capability query may predate the call. Require fresh samples from
        // this session, a confirmed phone sink and actual writes before overriding it.
        boolean adaptive = AudioRouteMemory.isActivePath(number(f,"pcm_path_id"));
        boolean livePhoneTx = (mixed || adaptive) && "verified".equals(f.get("pcm_route")) && up>0
                && "telephony".equals(f.get("pcm_route_observed"));
        String recovery = f.getOrDefault("pcm_tx_recovery", "none");
        if ("exhausted".equals(recovery) || "failed".equals(f.get("pcm_path_status"))) node(s,7,State.ERROR,
                "上行恢复已达上限，保留下行 · "+safe(f.getOrDefault("pcm_tx_reason","unknown")),now);
        else if ("rebinding".equals(recovery) || "rebuilding".equals(recovery))
            node(s,7,State.WARNING,"正在恢复运营商发送端口，等待新的写入证据",now);
        else if(!"call_redirect".equals(f.get("pcm_profile")) && !livePhoneTx && "missing".equals(f.get("pcm_cap_tx"))) node(s,7,State.ERROR,"系统未提供 Telephony Tx / 厂商发送端口，需要适配",now);
        else if("other".equals(f.get("pcm_route_observed"))) node(s,7,State.ERROR,"实际输出不是运营商发送端口，需要路由适配",now);
        else if(s.cloud != null && s.cloud.stalled) missingInput(s,now);
        else if(s.cloud != null && s.cloud.receivedBytes == 0)
            node(s,7,State.WAITING,"等待 N7 收到本次双工会话的上行音频",now);
        else if(s.cloud != null && s.cloud.queueStalled(now))
            node(s,7,State.ERROR,"N7 已收包，原始帧未持续出队，检查播放缓冲和上行速率",now);
        else if(s.cloud != null && s.cloud.socketStalled(now))
            node(s,7,State.ERROR,"原始帧已出队，写入 PCM 回环连接停滞",now);
        else if(s.cloud != null && s.cloud.writeStalled(up, measurementAt))
            node(s,7,State.ERROR,"N7 已收到上行 PCM，桥内写入持续未增加，检查播放队列、AudioTrack 和通话路由",now);
        else if ((s.cloud != null && s.cloud.silent(now)) || number(f,"pcm_up_silent_ms") >= 4000)
            node(s,7,State.WARNING,"最近上行持续全零，可能静音或无人说话，请双方轮流讲话确认",now);
        else if (s.cloud != null && age >= 8000 && s.upstreamRate >= 0 && s.upstreamRate < 12000
                && (s.upstreamRate > 0 || up == s.up))
            node(s,7,State.WARNING,"桥内上行写入偏少 · "+s.upstreamRate+" B/s，参考 16000 B/s",now);
        else node(s,7,"verified".equals(f.get("pcm_route"))&&up>0?State.OK:State.WAITING,
                    "verified".equals(f.get("pcm_route"))&&up>0?"已观察到上行写入及通话路由；对端听音仍需确认":"等待上行写入和路由证据",now);
        if(now-s.lastSampleLog>=5000) {
            s.lastSampleLog=now;
            log.accept("call_flow session="+s.sequence+" event=rates capture_bps="+s.captureRate
                    +" forward_bps="+s.forwardRate+" received_bps="+s.receiveRate+" bridge_uplink_bps="+s.upstreamRate
                    +(s.cloud == null || s.cloud.signalAt < 0 ? "" : " rx_signal_frames="+s.cloud.signalFrames
                        +" dequeued_frames="+s.cloud.dequeued+" socket_frames="+s.cloud.socketFrames)
                    +" transport="+s.transport);
        }
    }
    private void missingInput(Session s, long now) {
        node(s,7,State.WARNING,"N7 无有效上行音频，先恢复接收，再验证运营商写入",now);
    }

    private void sampleRelay(Session s, PCMRelayTelemetry.Sample relay, long now) {
        if (s.forwardAt < 0 || relay.downBytes() < s.relayDown || relay.upBytes() < s.relayUp) {
            s.cloud = "云端".equals(relay.transport()) ? new CloudUplink() : null;
            s.forwardAt = now;
            s.relayDown = relay.downBytes();
            s.relayUp = relay.upBytes();
            s.forwardRate = s.receiveRate = -1;
        } else if (now - s.forwardAt >= 3000) {
            long span = now - s.forwardAt;
            s.forwardRate = (relay.downBytes() - s.relayDown) * 1000 / span;
            s.receiveRate = (relay.upBytes() - s.relayUp) * 1000 / span;
            s.relayDown = relay.downBytes();
            s.relayUp = relay.upBytes();
            s.forwardAt = now;
        }
        long age = now - s.activeAt;
        rateNode(s,5,s.forwardRate,relay.downBytes(),age,
                s.transport + (s.transport.equals("VoBLE") ? " GATT 队列接收（折算 PCM）" : " 中转发送"),now);
        if (s.cloud != null) {
            boolean wasStalled = s.cloud.stalled;
            s.cloud.observe(relay, now);
            if (s.cloud.stalled) {
                node(s,6,State.ERROR,s.cloud.evidence(relay.ingress(), now),now);
                return;
            }
            if (wasStalled) s.receiveRate = -1; // discard the old zero-throughput window
            if (s.cloud.silent(now)) {
                node(s,6,State.WARNING,"云端仍在收包，最近上行持续全零，请核对 iPhone 静音和麦克风",now);
                return;
            }
        }
        rateNode(s,6,s.receiveRate,relay.upBytes(),age,s.transport+" 收到远端音频（PCM）",now);
    }
    private void rateNode(Session s,int index,long rate,long bytes,long age,String name,long now) {
        // Receiving bytes proves activity even if a short call cannot fill a rate window.
        State state = rate < 0 || age < 8000
                ? (bytes > 0 ? State.OK : State.RUNNING)
                : (rate < 12000 ? State.WARNING : State.OK);
        node(s,index,state,name+"："+(rate<0?"速率采样中":rate+" B/s，参考 16000 B/s")
                +"；累计 "+Math.max(0,bytes)+" B"+(state==State.WARNING?"；吞吐不足，排查该段阻塞／积压":""),now);
    }
    private static void resetRates(Session s) { s.rateAt=s.forwardAt=-1; s.captureRate=s.upstreamRate=s.forwardRate=s.receiveRate=-1; s.cloud=null; }
    private void node(Session s,int index,State state,String evidence,long now) {
        Node old=s.nodes[index];String issue=old.previousIssue;
        // A later throughput / teardown warning should not erase the cloud failure evidence.
        boolean preserve = (index==6 || index==7) && "云端".equals(s.transport) && !issue.isEmpty();
        if(state==State.ERROR || (state==State.WARNING && !preserve)) issue=evidence;
        boolean changed=old.state!=state;
        s.nodes[index]=new Node(id(index),TITLES[index],state,evidence,issue,changed?now-s.started:old.changedAt);
        if(changed) log.accept("call_flow session="+s.sequence+" node="+id(index)+" state="+state
                +" elapsed_ms="+(now-s.started)+" evidence="+evidence);
    }
    synchronized List<Snapshot> snapshots(long now) {
        List<Snapshot> result=new ArrayList<>();
        for(Session s:sessions.values()) result.add(new Snapshot(s.sequence,s.direction,s.carrier,s.ended,
                (s.ended?s.endedAt:now)-s.started,s.transport,s.completionOrder,List.copyOf(Arrays.asList(s.nodes))));
        Collections.reverse(result);return List.copyOf(result);
    }
    synchronized byte[] history(long now) throws java.io.IOException {
        var bytes=new java.io.ByteArrayOutputStream();
        var out=new java.io.DataOutputStream(bytes);
        out.writeInt(2);
        // Stream.toList is unavailable on Android 10–13 with this D8 configuration.
        List<Snapshot> values = new ArrayList<>();
        for (Snapshot snapshot : snapshots(now)) {
            if (snapshot.ended()) values.add(snapshot);
            if (values.size() == 6) break;
        }
        out.writeInt(values.size());
        for(var value:values) {
            out.writeLong(value.sequence);out.writeLong(value.elapsed);out.writeLong(value.completionOrder);
            out.writeUTF(value.direction);out.writeUTF(value.transport);
            for(var n:value.nodes) {
                out.writeUTF(n.state.name());out.writeUTF(n.evidence);
                out.writeUTF(n.previousIssue);out.writeLong(n.changedAt);
            }
        }
        out.flush();return bytes.toByteArray();
    }
    synchronized void restore(byte[] bytes) throws java.io.IOException {
        if(!sessions.isEmpty())return;
        if(bytes.length>128*1024)throw new java.io.IOException("history too large");
        var in=new java.io.DataInputStream(new java.io.ByteArrayInputStream(bytes));
        int version=in.readInt();
        if(version!=1&&version!=2)throw new java.io.IOException("unknown history version");
        int count=in.readInt();if(count<0||count>6)throw new java.io.IOException("history count invalid");
        List<Session> restored=new ArrayList<>();
        try {
            for(int i=0;i<count;i++) {
                Session s=new Session();s.sequence=in.readLong();s.endedAt=in.readLong();s.completionOrder=version>=2?in.readLong():s.sequence;
                if(s.sequence<1||s.sequence==Long.MAX_VALUE||s.endedAt<0)throw new java.io.IOException("history range invalid");
                s.direction=in.readUTF();s.transport=in.readUTF();s.carrier="ended";s.ended=true;
                for(int n=0;n<TITLES.length;n++)s.nodes[n]=new Node(id(n),TITLES[n],State.valueOf(in.readUTF()),in.readUTF(),in.readUTF(),in.readLong());
                restored.add(s);
            }
        } catch(IllegalArgumentException error){throw new java.io.IOException("history state invalid",error);}
        if(in.available()!=0)throw new java.io.IOException("history trailing data");
        // Commit only after the entire bounded file has been validated.
        Collections.reverse(restored);
        for(Session s:restored){sessions.put("history-"+s.sequence,s);sequence=Math.max(sequence,s.sequence);completionOrder=Math.max(completionOrder,s.completionOrder);}
    }
    static Snapshot select(List<Snapshot> values, boolean previous) {
        Snapshot selected=null;
        for (Snapshot value : values) if (value.ended == previous) {
            if(!previous)return value;
            if(selected==null||value.completionOrder>selected.completionOrder)selected=value;
        }
        return selected;
    }
    synchronized String export(long now) {
        StringBuilder text=new StringBuilder("AirSIM 通话流程诊断（只记录状态和计数，不含号码／录音）\n");
        for(var s:snapshots(now)) {
            text.append("\n流程 #").append(s.sequence).append(' ').append(s.direction).append(s.ended?" 已结束":" 运行中")
                .append(" transport=").append(s.transport).append(" elapsed_ms=").append(s.elapsed).append('\n');
            for(var n:s.nodes) text.append(n.id).append(' ').append(n.title).append(' ').append(n.state)
                .append(" at_ms=").append(n.changedAt).append(' ').append(n.evidence)
                .append(n.previousIssue.isEmpty() || n.previousIssue.equals(n.evidence)?"":" | 曾异常："+n.previousIssue).append('\n');
        }
        return text.toString();
    }
    private static String id(int i){return "N"+(i+1);}
    private static Map<String,String> parse(String report) {
        Map<String,String> f=new HashMap<>();
        if(report!=null&&report.length()<=8192)for(String word:report.split("\\s+")) {
            int at=word.indexOf('=');if(at>0)f.put(word.substring(0,at),word.substring(at+1));
        }
        return f;
    }
    private static String safe(String v){return v.matches("[a-z_]{1,64}")?v:"unknown";}
    private static long number(Map<String,String> f,String k){try{return Long.parseLong(f.get(k));}catch(Exception e){return -1;}}
}
