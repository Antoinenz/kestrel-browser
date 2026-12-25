import AppKit
import WebKit

@main struct Main {
    @MainActor static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        UserDefaults.standard.register(defaults: [
            "NSApplicationCrashOnExceptions": true,   // AppKit swallows them, which would leave a check waiting for ever
            "ApplePersistenceIgnoreState": true,      // no question about reopening windows after a crash
        ])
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
            case "--ubol-once":   // for looking closer: `NOTES=1 Spike5 --ubol-once a a ab`
                let site = Site()
                await site.start()
                for profiles in args.dropFirst() { print("\n\(profiles)"); _ = await Relaunch.step("ubol", profiles) }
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
        "--check-ubol": Extensions.checkUBOL,
        "--check-proton": Extensions.checkProton,
        "--check-private": Lifecycle.checkPrivate,
        "--check-teardown": Lifecycle.checkTeardown,
        "--check-first-call": Lifecycle.checkFirstCall,
        "--check-leftovers": Lifecycle.checkLeftovers,
        "--check-cost": Lifecycle.checkCost,
        "--check-cache": Cache.check,
        "--check-cache-limit": Cache.checkLimit,
        "--check-archive": Archive.check,
        "--check-keys": Keys.check,
        "--check-typed": {
            let site = Site()
            await site.start()
            for _ in 1...3 { for step in ["write", "read"] { _ = await Relaunch.step("typed", step) } }
        },
        "--clean": Cleaning.clean,
    ]
    /// Run in a process of their own by the checks above.
    let steps: [String: @MainActor ([String]) async -> Void] = [
        "write": Persistence.write, "read": Persistence.read, "ubol": Extensions.ubol, "private": Lifecycle.privateStep,
        "remove-first": Lifecycle.removeFirst, "list-first": Lifecycle.listFirst, "touch-first": Lifecycle.touchFirst, "teardown": Lifecycle.teardown, "release": Lifecycle.release,
        "first-view": Lifecycle.firstView, "views": Lifecycle.views, "spares": Lifecycle.spares,
        "cache-write": Cache.write, "cache-read": Cache.read, "cache-worker": Cache.worker, "fill": Cache.fill, "still-there": Cache.stillThere, "open-pages": Cache.openPages, "back": Cache.back, "empty-default": Cache.emptyDefault,
        "keys": Keys.step, "typed": Archive.typed, "archive-write": Archive.write, "archive-read": Archive.read,
    ]
}

@MainActor enum Cleaning {
    /// Removes every store of this app. The folders themselves are left for `rm`, see the README.
    static func clean() async {
        _ = WKWebsiteDataStore.nonPersistent()   // listing crashes if it is the first use of WebKit
        for id in await WKWebsiteDataStore.allDataStoreIdentifiers {
            do { try await WKWebsiteDataStore.remove(forIdentifier: id); print("removed \(id)") } catch { print("\(id): \(error.localizedDescription)") }
        }
        for root in Disk.roots() { print("still there: \(Disk.short(root.path(percentEncoded: false)))") }
    }
}
