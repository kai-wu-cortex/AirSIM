import CryptoKit
import Foundation

struct Slot: Codable {
    let id: String
    let slot_index: Int
    let sub_id: Int
}
struct Input: Decodable {
    struct Registration: Decodable { let device_id, agent: String }
    let registration: Registration
    let root: Data
    let mode: String
    let id: UUID?
    let number, body, box: String?
    let slot: Slot?
    let request: SealedSMS.Envelope?
    let time: Int64?
}
func run() throws -> Any {
    let input = try JSONDecoder().decode(Input.self, from: FileHandle.standardInput.readDataToEndOfFile())
    let channel = try SealedSMS(deviceID: input.registration.device_id, agentID: input.registration.agent,
                                smsKey: input.root.prefix(32),
                                localKey: input.mode == "unverified" ? Data() : input.root.dropFirst(32))
    let time = input.time ?? Int64(Date().timeIntervalSince1970)
    switch input.mode {
    case "roster":
        let slots = try channel.roster(input.box!, as: Slot.self, now: time)
        return try JSONSerialization.jsonObject(with: JSONEncoder().encode(slots))
    case "receipt":
        let r = try channel.receipt(input.box!, for: input.request!)
        return ["code": r.code, "segments": r.segments]
    default:
        let s = input.slot!
        let request = try channel.seal(.init(number: input.number!, body: input.body!, account: s.id,
                                               slot: s.slot_index, subscription: s.sub_id, time: time),
                                       id: input.id ?? UUID())
        return ["request": try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)),
                "command": request.command(agent: channel.agentID)]
    }
}
do { FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: run())) }
catch { print(#"{"rejected":true}"#) }
