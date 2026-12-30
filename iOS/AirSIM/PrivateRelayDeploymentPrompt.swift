/// Public instructions only. Never interpolate a profile, invitation or device credentials.
enum PrivateRelayDeploymentPrompt {
    static let text = """
    请用 Docker 在我授权的服务器上部署独立的 AirSIM 自建 Relay，让 iPhone 和安卓能通过它收发短信和通话。保留已有服务、配置和持久卷，不改生产 Relay。

    1. 先检查环境
    优先使用我提供的同版本源码。也可从 https://github.com/kai-wu-cortex/AirSIM 获取匹配版本。进入 push-relay-worker/self-hosted，先读 PRIVATE-RELAY.md 和 start.sh。缺少脚本时请向我索取对应源码。若没有终端权限，请给我可在服务器上运行的命令，并标明尚未执行。
    确认域名或固定公网 IPv4、DNS、Docker Engine、Docker Compose v2、端口占用和已有部署。若需要更改防火墙、反向代理或覆盖已有配置，先征得我确认。不要向我索取密码、私钥或配对码。

    2. 选择一种部署方式
    默认只部署自建 Relay。若我需要锁屏推送且有与 iPhone 客户端匹配的官方唤醒网关，首次启动时将它的 HTTPS 地址追加到命令末尾。不要猜测网关地址。自签名客户端需先核对 ALLOWED_BUNDLE_ID。
    将示例域名换成我的实际地址。用非交互方式执行，避免输出一次性二维码。
    • TCP 80 和 443 空闲且公网可达时，运行 ./start.sh relay.example.com 让 Caddy 管理证书。
    • 已有 HTTPS 入口时，运行 ./start.sh --external relay.example.com 并按文档反代至 127.0.0.1:8787，支持 WSS。只对外提供 /healthz、/v1/* 和 /v2/*，禁止公开维护端口和 Docker 套接字。

    3. 检查并交付
    运行 ./start.sh status，检查容器、证书、外部 HTTPS 的 /healthz 返回值和 WSS 连通性。区分已通过、失败和待手机验证的项目。给出服务地址、排错及保留数据的回退方法。
    请提示我在自己的可信终端进入上述目录运行 ./start.sh pair。不要将二维码、邀请链接或密钥发到聊天或日志。引导我在 5 分钟内用 iPhone「设置 → 设备 → 云端 Relay」（部分布局为「连接与设备 → 云端 Relay」）扫码，核对地址，与同一 Wi-Fi 下的 Android Standalone 同步或添加设备。按需手动开启官方唤醒，再检查心跳、短信和双向通话。
    """
}
