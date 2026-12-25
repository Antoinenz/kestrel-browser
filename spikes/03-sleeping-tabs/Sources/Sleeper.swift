import AppKit

/// Puts tabs to sleep, one at a time, for as long as memory stays short. The core picks the tab.
@MainActor final class Sleeper {
    private let browser: BrowserWindow
    private let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
    private var timer: Timer?
    private var isWorking = false
    var onSleep: ((Tab, Int) -> Void)?

    init(browser: BrowserWindow) {
        self.browser = browser
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.check() } }
        source.activate()
        // The system only tells of changes, and tabs also grow old while the level stays the same.
        timer = .scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        timer!.tolerance = 20
    }

    /// The level right now. The memory pressure source only reports the next change.
    static var pressure: Pressure {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        return level >= 4 ? .critical : level >= 2 ? .warning : .normal
    }

    private func check() {
        guard !isWorking, Self.pressure != .normal else { return }
        isWorking = true
        Task {
            while await step(Self.pressure) { try? await Task.sleep(for: .seconds(3)) }
            isWorking = false
        }
    }

    /// Puts at most one tab to sleep. False when there is none left to choose.
    func step(_ pressure: Pressure) async -> Bool {
        if pressure == .critical { browser.dropSpare() }
        let now = CACurrentMediaTime()
        var uses: [TabUse] = []
        // Pages of the same site can share a process. Each then counts for its part.
        let sharing = Dictionary(grouping: browser.tabs.filter { $0.webView != nil }, by: \.process).mapValues(\.count)
        for tab in browser.tabs where tab.webView != nil {
            uses.append(TabUse(id: tab.id, idleSeconds: UInt64(max(0, now - tab.lastSeen)), megabytes: UInt32(tab.megabytes / (sharing[tab.process] ?? 1)),
                               protected: await tab.protection() != nil))
        }
        let memory = ProcessInfo.processInfo.physicalMemory / 1_048_576
        guard let id = core.tabToSleep(tabs: uses, pressure: pressure, memory: memory), let tab = browser.tabs.first(where: { $0.id == id }),
              tab !== browser.selected else { return false }
        let freed = tab.megabytes
        await browser.sleep([tab])
        guard tab.isAsleep else { return false }
        onSleep?(tab, freed)
        return true
    }
}
