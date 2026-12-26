import AppKit
import BrowserCore
import Observation
import SystemConfiguration

/// The account with the sync server, and when to sync. The work is done in Rust, on a queue of its own.
@Observable final class Syncer {
    /// Nothing if nobody is signed in.
    private(set) var email: String?
    private(set) var isRunning = false
    private(set) var last: Date?
    /// Why the last time did not work. After `SignedOut` the user has to sign in again.
    private(set) var problem: SyncError?
    /// Who was signed in here before the server said no.
    private(set) var lost = ""

    @ObservationIgnored private let account: Account?
    /// The keys. A file that only this user can read and that stays out of the backups, for the same reason as in `PageKey`.
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let queue = DispatchQueue(label: "sync", qos: .utility)
    @ObservationIgnored private var isAskedAgain = false
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    /// Something came from another device. Whether there may be new names or profiles.
    @ObservationIgnored var onChange: (_ profiles: Bool) -> Void = { _ in }

    static var server: URL? { (Bundle.main.object(forInfoDictionaryKey: "Server") as? String).flatMap(URL.init) }

    init(storage: Storage, folder: URL, server: URL?) {
        file = folder.appending(path: "Account.key")
        let kept = try? Data(contentsOf: file)
        account = server.map { storage.account(post: Wire($0), kept: kept) }
        email = account?.email()
    }

    // MARK: When

    /// The first time a moment after the start, which has enough to do.
    func start() {
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        }
        let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        soon(after: 10)
    }
    /// Not more than once a minute.
    private func look() { if email != nil, last.map({ -$0.timeIntervalSinceNow > 60 }) ?? true { soon(after: 0) } }
    /// Bookmarks go up a moment after they are changed.
    func bookmarksChanged() { soon(after: 2) }
    private func soon(after seconds: Double) {
        guard email != nil else { return }
        waiting?.cancel()
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { await self?.sync() }
        }
    }

    func sync() async {
        guard email != nil else { return }
        guard !isRunning else { isAskedAgain = true; return }
        isRunning = true
        defer { isRunning = false }
        repeat {
            isAskedAgain = false
            let (bookmarks, history) = (Settings.syncsBookmarks, Settings.syncsHistory)
            do throws(SyncError) {
                let new = try await ask { try $0.sync(bookmarks: bookmarks, history: history) }
                (last, problem) = (.now, nil)
                if new.profiles || !new.bookmarks.isEmpty || !new.history.isEmpty { onChange(new.profiles) }
            } catch {
                problem = error
                // Some of it may have come before that.
                onChange(true)
                if error == .SignedOut { lose() }
            }
        } while isAskedAgain && problem == nil
    }
    private func lose() {
        (lost, email) = (email ?? "", nil)
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: The account

    /// Waits for the server, away from the main thread.
    func ask<T: Sendable>(_ job: @escaping @Sendable (Account) throws -> T) async throws(SyncError) -> T {
        guard let account else { throw .Offline }
        let result = await withCheckedContinuation { done in queue.async { done.resume(returning: Result { try job(account) }) } }
        do { return try result.get() } catch { throw error as? SyncError ?? .Broken(reason: "\(error)") }
    }
    func signUp(_ code: String, _ password: String, _ recovery: String) async throws(SyncError) {
        let mac = Self.mac
        enter(try await ask { try $0.signUp(code: code, password: password, recovery: recovery, device: mac) })
    }
    /// False if a code from an app has to follow.
    func signIn(_ email: String, _ password: String) async throws(SyncError) -> Bool {
        let mac = Self.mac
        guard let kept = try await ask({ try $0.signIn(email: email, password: password, device: mac) }) else { return false }
        enter(kept)
        return true
    }
    func second(_ code: String) async throws(SyncError) {
        let mac = Self.mac
        enter(try await ask { try $0.second(code: code, device: mac) })
    }
    func recover(_ email: String, _ recovery: String, _ password: String, next: String) async throws(SyncError) {
        let mac = Self.mac
        enter(try await ask { try $0.recover(email: email, recovery: recovery, password: password, nextRecovery: next, device: mac) })
    }
    /// What is here stays, and what is in the account too.
    func signOut() async {
        _ = try? await ask { $0.signOut() }
        forget()
    }
    func delete() async throws(SyncError) {
        try await ask { try $0.deleteAccount() }
        forget()
    }
    /// After `Tampered`, if the user wants it.
    func startOver() async {
        _ = try? await ask { $0.startOver() }
        await sync()
    }

    private func enter(_ kept: Data) {
        try? FileManager.default.removeItem(at: file)
        FileManager.default.createFile(atPath: file.path, contents: kept, attributes: [.posixPermissions: 0o600])
        var (file, values) = (file, URLResourceValues())
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
        (email, problem, last, lost) = (account?.email(), nil, nil, "")
        Task { await sync() }
    }
    private func forget() {
        try? FileManager.default.removeItem(at: file)
        (email, problem, last, lost) = (nil, nil, nil, "")
    }

    /// What the user calls this Mac. Only their own devices can read it.
    private static var mac: String { SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac" }
}

/// Carries what Rust has sealed and signed to the server.
private nonisolated final class Wire: Post {
    private let server: URL
    private let connection: URLSession

    init(_ server: URL) {
        self.server = server
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.urlCache = nil
        settings.timeoutIntervalForRequest = 60
        // macOS would tell the versions of everything and the languages of the user.
        settings.httpAdditionalHeaders = ["User-Agent": "sync", "Accept-Language": "en"]
        connection = URLSession(configuration: settings)
    }

    func send(path: String, body: Data, headers: [Header]) -> Answer? {
        var request = URLRequest(url: server.appending(path: path))
        (request.httpMethod, request.httpBody) = ("POST", body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for header in headers { request.setValue(header.value, forHTTPHeaderField: header.name) }
        let (done, box) = (DispatchSemaphore(value: 0), Box())
        connection.dataTask(with: request) { data, response, _ in
            if let data, let response = response as? HTTPURLResponse { box.answer = Answer(status: UInt16(clamping: response.statusCode), body: data) }
            done.signal()
        }.resume()
        done.wait()
        return box.answer
    }
    /// Written before the signal and read after it.
    private final class Box: @unchecked Sendable { var answer: Answer? }
}
