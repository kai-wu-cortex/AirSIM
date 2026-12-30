// A marker beyond the first 40 cross-faded samples identifies original frames.
for (delay, limit) in [(5, 4), (21, 1), (21, 4), (61, 1), (61, 4), (501, 4)] {
    var queue = CloudPCMUplinkSendQueue()
    var due = -1, inFlight = Data(), sent = 0, timeline = ""
    for ms in 0..<15_000 {
        let now = Double(ms) / 1000
        if ms.isMultiple(of: 20) {
            var frame = Data(repeating: 1, count: 320)
            frame[160] = UInt8(truncatingIfNeeded: ms / 20)
            frame[161] = UInt8(ms / 20 / 256)
            queue.enqueue(frame, at: now)
        }
        if due == ms {
            timeline += "\(ms) \(inFlight.base64EncodedString())\n"
            sent += inFlight.count / 320
            inFlight = Data()
            queue.complete(at: now)
        }
        if ms.isMultiple(of: 20) || ms == due, let packet = queue.next(at: now, maximumFrames: limit) {
            precondition(packet.count <= 320 * limit)
            inFlight = packet
            due = ms + delay
        }
    }
    precondition(sent + inFlight.count / 320 + queue.pendingPackets + Int(queue.droppedPackets) == 750)
    print("iOS callback_ms=\(delay) maximum=\(limit) completed=\(sent) evicted=\(queue.droppedPackets)")
    try timeline.write(toFile: "swift-\(delay)-\(limit)", atomically: true, encoding: .utf8)
}
