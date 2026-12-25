import AppKit
import BrowserCore

/// Puts tabs to sleep, one at a time, for as long as memory stays short. The core picks the tab.
final class Sleeper {
    private let session: Session
    private let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
    private var timer: Timer?
    private var isWorking = false

    init(session: Session) {
        self.session = session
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
    private func step(_ pressure: Pressure) async -> Bool {
        if pressure == .critical { session.spares.forEach { $0.dropSpare() } }
        let now = CACurrentMediaTime()
        let awake = session.windows.flatMap(\.tabs).filter { $0.webView != nil }
        // Pages of the same site can share a process. Each then counts for its part.
        let sharing = Dictionary(grouping: awake, by: \.process).mapValues(\.count)
        var uses: [TabUse] = []
        for tab in awake {
            uses.append(TabUse(id: tab.id, idleSeconds: UInt64(max(0, now - tab.lastSeen)), megabytes: UInt32(tab.megabytes / (sharing[tab.process] ?? 1)),
                               protected: await tab.protection() != nil))
        }
        let memory = ProcessInfo.processInfo.physicalMemory / 1_048_576
        guard let core = session.windows.first?.profile.core, let id = core.tabToSleep(tabs: uses, pressure: pressure, memory: memory),
              let tab = awake.first(where: { $0.id == id }), let owner = tab.owner, tab !== owner.selected else { return false }
        await owner.sleep([tab])
        return tab.isAsleep
    }
}
