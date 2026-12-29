import Foundation

// What tells two USB devices of one model apart, from the sysfs entry of their
// sound card.
//
// A device without a serial number is known only while it stays connected: what
// comes after it may be another one. USB gives its device numbers out again, so
// the connection is known by the inode of its sysfs folder, which the 64-bit
// kernels that MASC supports use once in a boot, and by that boot.
enum UsbIdentity: Equatable {
    case elsewhere // not on USB
    case connection(value: String, label: String) // a person can compare the label
    case unknown // sysfs does not tell it from the next device

    // Different for every identity; a part of the IDs that people save.
    var key: String {
        switch self {
        case .elsewhere: return ""
        case .connection(let value, _): return "=\(value)"
        case .unknown: return "?"
        }
    }
    // How a list names a device, which may share its name with another one.
    func title(_ name: String, shared: Bool) -> String {
        switch self {
        case .elsewhere: return name
        case .connection(_, let label): return shared ? "\(name) (\(label))" : name
        case .unknown: return "\(name) (cannot be identified)"
        }
    }
    // Why an unknown device is not opened.
    static func refusal(_ name: String) -> String {
        "\(name) cannot be selected: /sys does not tell it from another USB device of its model"
    }

    init(card: Int32, sound: String = "/sys/class/sound", boot: String = "/proc/sys/kernel/random/boot_id") {
        func text(_ path: String) -> String? {
            let found = try? String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            return found?.isEmpty == false ? found : nil
        }
        let files = FileManager.default, entry = "\(sound)/card\(card)"
        let device = URL(fileURLWithPath: "\(entry)/device").resolvingSymlinksInPath()
        let bus = try? files.destinationOfSymbolicLink(atPath: "\(device.path)/subsystem")
        // A card without a device of its own is made by software.
        let otherBus = bus.map { !$0.hasSuffix("/usb") } ?? (files.fileExists(atPath: entry) && !files.fileExists(atPath: "\(entry)/device"))
        guard card >= 0, !otherBus else { self = .elsewhere; return }
        // The card hangs under its USB device or under one interface of it.
        let folder = [device, device.deletingLastPathComponent()].map(\.path).first { text("\($0)/busnum") != nil }
        var place = stat()
        if let folder, let serial = text("\(folder)/serial") {
            self = .connection(value: serial, label: serial)
        } else if let folder, let hub = text("\(folder)/busnum"), let number = text("\(folder)/devnum"), stat(folder, &place) == 0, let started = text(boot) {
            let label = "USB \(hub):\(number)"
            self = .connection(value: "\(label) \(place.st_ino) \(started)", label: label)
        } else { self = .unknown }
    }
}
