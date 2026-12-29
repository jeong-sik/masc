import Foundation

// What tells two USB devices of one model apart, from the sysfs entry of their
// sound card. `label` is what a person can compare; both are empty for a card
// that is not on USB.
//
// A device without a serial number is known only while it stays connected: what
// comes after it may be another one. USB gives its device numbers out again, so
// the connection is known by the inode of its sysfs folder, which the 64-bit
// kernels that MASC supports use once in a boot, and by that boot.
struct UsbIdentity: Equatable {
    let value: String, label: String
}

extension UsbIdentity {
    // Stands for a boot that cannot be read: such an ID ends with its process.
    private static let unknownBoot = UUID().uuidString
    init(card: Int32, sound: String = "/sys/class/sound", boot: String = "/proc/sys/kernel/random/boot_id") {
        func text(_ path: String) -> String? {
            let found = try? String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            return found?.isEmpty == false ? found : nil
        }
        // A sound card hangs under one interface of its USB device.
        let device = card < 0 ? nil : URL(fileURLWithPath: "\(sound)/card\(card)/device").resolvingSymlinksInPath().deletingLastPathComponent().path
        var folder = stat()
        if let device, let serial = text("\(device)/serial") {
            self.init(value: serial, label: serial)
        } else if let device, let bus = text("\(device)/busnum"), let number = text("\(device)/devnum") {
            let label = "USB \(bus):\(number)", connection = stat(device, &folder) == 0 ? String(folder.st_ino) : UUID().uuidString
            self.init(value: "\(label) \(connection) \(text(boot) ?? Self.unknownBoot)", label: label)
        } else { self.init(value: "", label: "") }
    }
}
