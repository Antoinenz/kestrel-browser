import AppKit
import WebKit

@main struct Main {
    @MainActor static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        // AppKit swallows exceptions, which would leave a check waiting for ever.
        UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let args = Array(CommandLine.arguments.dropFirst())
        Task {
            switch args.first {
            case "--step": await steps[args[1]]!(Array(args.dropFirst(2)))
            case let name?: if let check = checks[name] { await check() } else { print("unknown check: \(name)") }
            case nil: print("checks: \(checks.keys.sorted().joined(separator: " "))")
            }
            exit(0)
        }
    }

    let checks: [String: @MainActor () async -> Void] = [
        "--check-isolation": Isolation.check,
        "--check-relaunch": Persistence.check,
        "--check-extensions": Extensions.check,
        "--clean": Cleaning.clean,
    ]
    /// Run in a process of their own by the checks above.
    let steps: [String: @MainActor ([String]) async -> Void] = [
        "write": Persistence.write, "read": Persistence.read,
    ]
}

@MainActor enum Cleaning {
    /// Removes every store of this app. The folders themselves are left for `rm`, see the README.
    static func clean() async {
        for id in await WKWebsiteDataStore.allDataStoreIdentifiers {
            do { try await WKWebsiteDataStore.remove(forIdentifier: id); print("removed \(id)") } catch { print("\(id): \(error.localizedDescription)") }
        }
        for root in Disk.roots() { print("still there: \(Disk.short(root.path(percentEncoded: false)))") }
    }
}
