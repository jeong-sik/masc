import CoreMIDI
import Foundation

// Each probe runs in its own process. Keep one client without ports or
// endpoints until Bash exits so MIDIServer stays up between probes.
guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Expected the native test script path\n".utf8))
    exit(1)
}
var owner = MIDIClientRef()
let rc = MIDIClientCreate("MASC CI tests" as CFString, nil, nil, &owner)
guard rc == noErr else {
    FileHandle.standardError.write(Data("CoreMIDI test client failed (\(rc))\n".utf8))
    exit(1)
}

let suite = Process()
suite.executableURL = URL(fileURLWithPath: "/bin/bash")
suite.arguments = ["--noprofile", "--norc", "-e", "-o", "pipefail", CommandLine.arguments[1]]
try suite.run()
suite.waitUntilExit()
exit(suite.terminationReason == .exit ? suite.terminationStatus : 128 + suite.terminationStatus)
