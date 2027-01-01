import Foundation

// Audio and MIDI drivers stamp their data in host ticks; one tick is
// numer/denom nanoseconds. DispatchTime counts nanoseconds of the same clock.
struct HostClock {
    let numer: UInt32
    let denom: UInt32
#if canImport(Darwin)
    init?() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        guard timebase.numer > 0, timebase.denom > 0 else { return nil }
        numer = timebase.numer; denom = timebase.denom
    }
    static func now() -> UInt64 { mach_absolute_time() }
    var json: [String: Any] { ["kind": "mach-host-time", "numer": numer, "denom": denom] }
    // DispatchTime has already converted the Mach ticks into nanoseconds.
    static var uptimeJSON: [String: Any] { ["kind": "mach-nanoseconds"] }
#else
    // Linux drivers and DispatchTime both use CLOCK_MONOTONIC in nanoseconds.
    init?() { numer = 1; denom = 1 }
    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    static var uptimeJSON: [String: Any] { ["kind": "linux-monotonic", "numer": 1, "denom": 1] }
    var json: [String: Any] { Self.uptimeJSON }
#endif
}
