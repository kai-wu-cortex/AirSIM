import Foundation

/// Only public deployment parameters. Never read a pairing, invitation, existing
/// Relay address, push token or key. The gateway is included only by explicit choice.
enum PrivateRelayDeploymentPrompt {
    static func make(bundleID: String?, address: String = "",
                     gateway: String? = nil, includeGateway: Bool = false) -> String? {
        guard let bundleID, bundleID.utf8.count <= 255,
              bundleID.range(of: #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+\z"#, options: .regularExpression) != nil
        else { return nil }
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        var host = ""
        if !input.isEmpty {
            guard let origin = PrivateRelayFormat.enteredOrigin(input), origin != gateway,
                  let url = URL(string: origin), let name = url.host, name.contains("."),
                  !name.hasSuffix(".local"), !name.hasSuffix(".localhost"),
                  !RelayEgressGate.isLocalRequest(URLRequest(url: url)) else { return nil }
            host = String(origin.dropFirst("https://".count))
            if let first = UInt8(name.prefix(while: { $0 != "." })), name.allSatisfy({ $0.isNumber || $0 == "." }),
               first == 0 || first >= 224 { return nil }
        }
        let target = host.isEmpty
            ? "优先用我的域名，否则用已核实可入站的固定公网 IPv4。将地址赋给 HOST，不带协议或路径。"
            : "确认 \(host) 指向目标主机。"
        let wake: String
        if includeGateway {
            guard let gateway, PrivateRelayFormat.origin(gateway) == gateway else { return nil }
            wake = "只部署用户的自建 Relay。唤醒网关由签名方维护，只配置命令中的网关地址。匿名检查网关 /v1/wake/healthz，只有 404 或 405 时才兼容检查旧版 /healthz。必须返回 ok=true、service=airsim-wake，普通 Relay 的健康响应不能算唤醒可用。已有实例若网关不同，先征得我确认再更新 WAKE_GATEWAY_URL 和执行 ./start.sh update。不要安装或索取 Apple 密钥。"
        } else {
            wake = "默认不配置官方唤醒网关。"
        }
        let suffix = includeGateway ? (gateway.map { " " + $0 } ?? "") : ""
        let enable = includeGateway ? "确认 iPhone 唤醒网关与 WAKE_GATEWAY_URL 一致，检查连接后手动开启唤醒。" : "官方唤醒需手动开启。"
        let external = host.contains(":")
        let mode = external ? "用已有 HTTPS 反代。" :
            "公网 TCP 80、443 可用时由 Caddy 自动签证书。已有 HTTPS 反代时改用 ./start.sh --external。"
        let destination = host.isEmpty ? "\"$HOST\"" : host
        return """
        请在我已授权的服务器上直接部署 AirSIM 扫码版自建 Relay，自动执行到验收并交付扫码入口。仅遇缺少权限、目标不明或服务冲突时一次问清。勿索取密码、私钥或配对码。

        1. \(target)检查 DNS、端口、磁盘、Git、Docker Engine 和 Compose v2，按授权补齐。保留生产服务和持久卷，隔离目录、AIRSIM_PRIVATE_PROJECT 和端口。已有实例核对 .private-relay.env 和 ./start.sh status，匹配且健康就复用。未经允许不覆盖配置、不改防火墙。
        2. 缺少源码时在新目录执行
        git clone --depth 1 --branch v0.9.13 https://github.com/kai-wu-cortex/AirSIM.git AirSIM-0.9.13
        cd AirSIM-0.9.13/push-relay-worker/self-hosted
        3. 核对 PRIVATE-RELAY.md 和 start.sh。\(mode)反代仅转发 /healthz、/v1/*、/v2/* 到 127.0.0.1:8787，支持 WebSocket 和长轮询。\(wake)首次部署用非交互命令
        ALLOWED_BUNDLE_ID=\(bundleID) ./start.sh \(external ? "--external " : "")\(destination)\(suffix) >/dev/null
        4. 用 ./start.sh status 检查容器，外网验证 HTTPS、WSS 和 /healthz。核对 ok、service、origin、private_bundle_id、wake_gateway 及 private_relay、e2e_sms、agent_command_routing 三项能力。按授权修复并复测，未实测项标明待验证。
        5. 在我的私密终端用 ./start.sh pair 显示二维码。无法私密展示就给一条含目录及项目名的扫码命令。勿将二维码、邀请链接或令牌写入对话、日志或公网。引导我 5 分钟内用 iPhone「设置 → 设备 → 云端 Relay → 服务器配置」扫码，同一 Wi-Fi 同步安卓。迁移先补收短信，点「更换自建 Relay」，中断可退回。\(enable)简报地址、验收结果、回退方法和通话短信测试步骤。
        """
    }
}
