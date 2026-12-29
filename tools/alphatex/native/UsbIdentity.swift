import Foundation

// What tells two USB devices of one model apart, from the sysfs entry of their
// sound card. `label` is what a person can compare; both are empty for a card
// that is not on USB.
//
// A device without a serial number is known only while it stays connected. The
// kernel numbers each connection anew, so an ID that was made from one names
// nothing after the device leaves: what comes next may be another device.
struct UsbIdentity: Equatable {
    let value: String, label: String
    init(card: Int32, sound: String = "/sys/class/sound", boot: String = "/proc/sys/kernel/random/boot_id") {
        func text(_ path: String) -> String? {
            let found = try? String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            return found?.isEmpty == false ? found : nil
        }
        // A sound card hangs under one interface of its USB device.
        let device = card < 0 ? nil : URL(fileURLWithPath: "\(sound)/card\(card)/device").resolvingSymlinksInPath().deletingLastPathComponent().path
        if let device, let serial = text("\(device)/serial") {
            value = serial; label = serial
        } else if let device, let bus = text("\(device)/busnum"), let number = text("\(device)/devnum") {
            label = "USB \(bus):\(number)"; value = "\(label) \(text(boot) ?? "")"
        } else { value = ""; label = "" }
    }
}
