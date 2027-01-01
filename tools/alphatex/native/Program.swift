import Foundation

// What every music program does around its own work: one JSON object per line
// on stdout, commands as lines on stdin, and a stop instead of a sudden end.
func encoded(_ value: [String: Any]) throws -> Data {
    var line = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    line.append(10)
    return line
}
func emit(_ value: [String: Any]) throws { try FileHandle.standardOutput.write(contentsOf: encoded(value)) }
func report(_ message: String) {
    try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
}
func diagnostic(_ error: Error) { report(String(describing: error)) }

// The installer can exercise the running program and its JSON writer without
// opening a device, file or GUI. The identity belongs to this entry point.
func reportRuntimeIfRequested(_ program: String) -> Bool {
    guard CommandLine.arguments.dropFirst().elementsEqual(["--runtime-info"]) else { return false }
    do {
        try emit(["kind": "runtime-info", "schemaVersion": 1, "program": program,
                  "pid": ProcessInfo.processInfo.processIdentifier])
    } catch {
        diagnostic(error)
        exit(1)
    }
    return true
}

// The caller keeps the returned sources for as long as it wants the signals.
func onStopSignals(on queue: DispatchQueue = .main, _ stop: @escaping () -> Void) -> [DispatchSourceSignal] {
    [SIGINT, SIGTERM, SIGHUP].map { number in
        _ = signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
        source.setEventHandler(handler: stop)
        source.resume()
        return source
    }
}

// Reading blocks, so it has its own thread. Lines and the end of input reach
// `queue` in the order they were read.
func readCommands(on queue: DispatchQueue = .main, _ receive: @escaping (String) -> Void, end: @escaping () -> Void) {
    DispatchQueue.global().async {
        eachInputLine { line in queue.async { receive(line) } }
        queue.async { end() }
    }
}
// Reads the descriptor and not `readLine`: glibc's `exit` waits for a stdio
// stream that another thread is reading, so a program that was done would stay
// until its input closed.
private func eachInputLine(_ receive: (String) -> Void) {
    var pending: [UInt8] = [], chunk = [UInt8](repeating: 0, count: 64 * 1024)
    let newline = UInt8(ascii: "\n")
    while true {
        let count = read(STDIN_FILENO, &chunk, chunk.count)
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else { break }
        pending += chunk[..<count]
        while let end = pending.firstIndex(of: newline) {
            receive(String(decoding: pending[..<end], as: UTF8.self))
            pending.removeFirst(end + 1)
        }
    }
    if !pending.isEmpty { receive(String(decoding: pending, as: UTF8.self)) }
}
