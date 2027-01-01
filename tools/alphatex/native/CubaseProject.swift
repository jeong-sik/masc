import AppKit
import Foundation

struct CubaseError: LocalizedError {
    let detail: String
    var errorDescription: String? { detail }
    init(_ detail: String) { self.detail = detail }
}

@main enum CubaseMain {
    @MainActor static func main() async {
        if reportRuntimeIfRequested("music-cubase") { return }
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            guard args.count == 2, args[0] == "discover" || args[0] == "open" else {
                throw CubaseError("Choose discover or open and a local Cubase project")
            }
            let project = URL(fileURLWithPath: args[1]).standardizedFileURL
            guard project.pathExtension.lowercased() == "cpr",
                  try project.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CubaseError("Choose a regular .cpr project file")
            }
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: project).compactMap { url -> Bundle? in
                guard let app = Bundle(url: url), let id = app.bundleIdentifier,
                      id.hasPrefix("com.steinberg.cubase"),
                      id.dropFirst("com.steinberg.cubase".count).allSatisfy({ $0.isNumber }) else { return nil }
                return app
            }
            guard let app = apps.max(by: {
                let a = $0.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                let b = $1.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                return a.compare(b, options: .numeric) == .orderedAscending
            }) else { throw CubaseError("Cubase is not registered to open .cpr projects on this Mac") }
            let name = app.bundleURL.deletingPathExtension().lastPathComponent
            if args[0] == "open" {
                let _: NSRunningApplication = try await NSWorkspace.shared.open([project], withApplicationAt: app.bundleURL,
                                                       configuration: NSWorkspace.OpenConfiguration())
            }
            print(name)
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
