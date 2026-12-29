import Foundation

// A sound card that is connected now. ALSA names two USB devices of one model
// in the order they appear, so the ID of a USB card is made from its name and
// from what tells such devices apart. Any other card keeps its ALSA name.
struct SoundCard {
    let index: Int32, id: String, name: String, usb: UsbIdentity
    private static let usbKey = "usb:", cardKey = "CARD=", deviceKey = ",DEV="
    private var identity: String {
        guard usb != .elsewhere else { return "plughw:\(Self.cardKey)\(id)" }
        var digest = Digest()
        digest.update(Data("\(name)\0\(usb.key)".utf8))
        return Self.usbKey + digest.finish().prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    func uid(device: Int32) -> String { "\(identity)\(Self.deviceKey)\(device)" }

    // The card that an ID names now and what ALSA calls the device. A name
    // without a card, such as "default", is whatever the system makes of it.
    static func find(_ uid: String, in connected: () throws -> [SoundCard]) throws -> (card: SoundCard?, pcm: String) {
        let gone = AudioFailure("the selected sound card was removed or changed; select it again")
        if uid.hasPrefix(usbKey) {
            guard let end = uid.range(of: deviceKey) else { throw AudioFailure("invalid sound device ID \(uid)") }
            let found = try connected().filter { $0.identity == uid[..<end.lowerBound] }
            if let card = found.first, card.usb == .unknown { throw AudioFailure(UsbIdentity.refusal(card.name)) }
            guard found.count < 2 else {
                throw AudioFailure("two sound cards named \(found[0].name) report one serial number; leave just the intended one connected")
            }
            guard let card = found.first else { throw gone }
            return (card, "plughw:\(cardKey)\(card.id)\(uid[end.lowerBound...])")
        }
        guard let start = uid.range(of: cardKey) else {
            guard !uid.contains(":") else { throw AudioFailure("name the sound card of \(uid) with \(cardKey)") }
            return (nil, uid)
        }
        let id = uid[start.upperBound...].prefix { $0 != "," }
        guard let card = try connected().first(where: { $0.id == id }) else { throw gone }
        guard card.usb == .elsewhere else {
            throw AudioFailure("\(card.name) is a USB device, whose ALSA name can move to another one; select it by its ID in the device list")
        }
        return (card, uid)
    }
}
