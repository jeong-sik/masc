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
    // Stands for a connection that cannot be told from the next one: such an
    // ID ends with its process.
    private static let unknown = UUID().uuidString
    init(card: Int32, sound: String = "/sys/class/sound", boot: String = "/proc/sys/kernel/random/boot_id") {
        func text(_ path: String) -> String? {
            let found = try? String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            return found?.isEmpty == false ? found : nil
        }
        let files = FileManager.default, entry = "\(sound)/card\(card)"
        let device = URL(fileURLWithPath: "\(entry)/device").resolvingSymlinksInPath()
        let bus = try? files.destinationOfSymbolicLink(atPath: "\(device.path)/subsystem")
        // A card without a device of its own is made by software.
        let elsewhere = bus.map { !$0.hasSuffix("/usb") } ?? (files.fileExists(atPath: entry) && !files.fileExists(atPath: "\(entry)/device"))
        guard card >= 0, !elsewhere else { self.init(value: "", label: ""); return }
        // The card hangs under its USB device or under one interface of it.
        let folder = [device, device.deletingLastPathComponent()].map(\.path).first { text("\($0)/busnum") != nil }
        var place = stat()
        if let folder, let serial = text("\(folder)/serial") {
            self.init(value: serial, label: serial)
        } else if let folder, let hub = text("\(folder)/busnum"), let number = text("\(folder)/devnum"), stat(folder, &place) == 0, let started = text(boot) {
            let label = "USB \(hub):\(number)"
            self.init(value: "\(label) \(place.st_ino) \(started)", label: label)
        } else { self.init(value: "\(Self.unknown) \(card)", label: "card \(card)") }
    }
}
