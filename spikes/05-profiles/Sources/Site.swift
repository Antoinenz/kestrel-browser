import Foundation
import Network

/// A site served from inside the app. Every answer carries its own number and every request is written down,
/// so a page that came from a cache can be told from one that came from here.
final class Site: @unchecked Sendable {
    static let home = URL(string: "http://localhost:47655")!

    /// Caching headers to compare. The name is part of the address: /page/<kind>/<anything>.
    static let kinds: KeyValuePairs = [
        "fresh": "Cache-Control: max-age=3600\r\nETag: \"v1\"\r\n",
        "expired": "Cache-Control: max-age=1\r\nETag: \"v1\"\r\n",
        "no-cache": "Cache-Control: no-cache\r\nETag: \"v1\"\r\n",
        "etag-only": "ETag: \"v1\"\r\n",
        "dated": "Last-Modified: Sat, 01 Nov 2025 10:00:00 GMT\r\n",
        "silent": "",
        "no-store": "Cache-Control: no-store\r\n",
    ]

    private struct Request {
        let path: String, query: [String: String], headers: [String: String]
        init?(_ data: Data?) {
            guard let data else { return nil }
            let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
            let first = lines[0].split(separator: " ")
            guard first.count > 1, let url = URLComponents(string: String(first[1])) else { return nil }
            path = url.path
            query = Dictionary((url.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { a, _ in a }
            headers = Dictionary(lines.dropFirst().compactMap { line in
                line.firstIndex(of: ":").map { (line[..<$0].lowercased(), line[line.index(after: $0)...].trimmingCharacters(in: .whitespaces)) }
            }) { a, _ in a }
        }
    }

    private let queue = DispatchQueue(label: "site")
    private var listener: NWListener?
    private var hits: [String] = []
    private var number = 0
    /// 5 MB of random bytes. Each answer changes the first few, so that no two are the same.
    private lazy var noise = Data((0..<(5 << 17)).flatMap { _ in withUnsafeBytes(of: UInt64.random(in: .min ... .max), Array.init) })

    func start() async {
        let options = NWParameters.tcp
        options.requiredInterfaceType = .loopback
        options.allowLocalEndpointReuse = true
        let listener = try! NWListener(using: options, on: 47655)
        listener.newConnectionHandler = { [self] c in
            c.start(queue: queue)
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
                guard let request = Request(data) else { return c.cancel() }
                let (status, headers, body) = answer(request)
                let head = "HTTP/1.1 \(status) X\r\n\(headers)Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
            }
        }
        await withCheckedContinuation { done in
            listener.stateUpdateHandler = {
                if case .ready = $0 { done.resume() }
                if case .failed(let error) = $0 { fatalError("the port is taken: \(error)") }
                if case .waiting(let error) = $0 { fatalError("the port is taken: \(error)") }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
    }

    /// From here on every connection is refused, as with a site that is down.
    func stop() async {
        listener?.cancel()
        listener = nil
        try? await Task.sleep(for: .milliseconds(200))
    }

    private func answer(_ r: Request) -> (Int, String, Data) {
        let html = "Content-Type: text/html; charset=utf-8\r\n", text = "Content-Type: text/plain\r\n", script = "Content-Type: text/javascript\r\n"
        if r.path == "/hits" {
            defer { hits = [] }
            return (200, text, Data(hits.joined(separator: "\n").utf8))
        }
        number += 1
        let parts = r.path.split(separator: "/").map(String.init)
        let caching = Self.kinds.first { parts.count > 1 && $0.key == parts[1] }?.value
        if let caching {
            let known = caching.contains("ETag") && r.headers["if-none-match"] != nil || caching.contains("Last-Modified") && r.headers["if-modified-since"] != nil
            hits.append("\(known ? 304 : 200) \(r.path)")
            if known { return (304, caching, Data()) }
        } else {
            hits.append("200 \(r.path)")
        }
        let rest = parts.dropFirst().joined(separator: "/")
        switch parts.first {
        case nil: return (200, html + "Cache-Control: no-store\r\n", Data("<title>Home</title>Home".utf8))
        case "page":
            return (200, html + caching!, Data("""
            <title>\(rest)</title><link rel=stylesheet href="/style/\(rest)"><script>window.seen = {page: \(number)}</script>
            <script src="/script/\(rest)"></script><h1>\(rest)</h1><img src="/image/\(rest)">\(Pages.blocks(20))
            """.utf8))
        case "style": return (200, "Content-Type: text/css\r\n" + caching!, Data("body{--n:\(number)}".utf8))
        case "script": return (200, script + caching!, Data("seen.script = \(number)".utf8))
        case "image": return (200, "Content-Type: image/svg+xml\r\n" + caching!, Data("<svg xmlns='http://www.w3.org/2000/svg' width='50' height='50'><circle r='50'/></svg>".utf8))
        case "data": return (200, text + caching!, Data("\(number)".utf8))
        case "big":   // /big/<KB>/<name>
            var body = noise.prefix((Int(parts.count > 1 ? parts[1] : "") ?? 5120) * 1024)
            withUnsafeBytes(of: number) { body.replaceSubrange(0..<8, with: $0) }
            return (200, "Content-Type: application/octet-stream\r\nCache-Control: max-age=86400\r\n", body)
        case "set-cookies":
            let mark = r.query["mark"] ?? ""
            return (200, text + "Cache-Control: no-store\r\nSet-Cookie: http_lasting=\(mark); Max-Age=86400; Path=/; HttpOnly\r\nSet-Cookie: http_session=\(mark); Path=/; HttpOnly\r\n", Data("ok".utf8))
        case "see-cookies": return (200, text + "Cache-Control: no-store\r\n", Data((r.headers["cookie"] ?? "").utf8))
        case "worker.js":
            return (200, script + "Cache-Control: no-store\r\n", Data("""
            addEventListener('install', () => skipWaiting());
            addEventListener('activate', e => e.waitUntil(clients.claim()));
            addEventListener('fetch', e => { if (new URL(e.request.url).pathname === '/who') e.respondWith(new Response('\(r.query["mark"] ?? "")')) });
            """.utf8))
        case "who": return (200, text + "Cache-Control: no-store\r\n", Data("site".utf8))
        default:
            if let page = Pages.all[r.path] { return (200, html + (r.path == "/other" ? "Cache-Control: no-store\r\n" : "Cache-Control: no-cache\r\nETag: \"v1\"\r\n"), Data(page.utf8)) }
            return (404, text, Data())
        }
    }

    /// What the site was asked for since the last time, read the same way from any process.
    static func hits() async -> [String] {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let (data, _) = try? await session.data(from: home.appending(path: "hits")) else { return ["site is down"] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }
}

enum Pages {
    static func blocks(_ n: Int) -> String {
        (0..<n).map { "<h2>Part \($0)</h2><p>\(String(repeating: "Some words about part \($0). ", count: 25))</p>" }.joined()
    }
    static func app(_ caching: String) -> String {
        """
        <title>App</title><div id=root></div><script>
        // Like most web apps: starts empty, asks for its content and builds the page itself.
        window.runs = 1; localStorage.visits = +(localStorage.visits ?? 0) + 1; root.innerHTML = '';
        fetch('/data/\(caching)/app').then(r => r.text()).then(n => { root.innerHTML = `<h1>Answer ${n}</h1>` + '<p>Some words from the app. </p>'.repeat(100) }, e => { root.textContent = 'could not load' })
        </script>
        """
    }
    static let all: [String: String] = [
        "/other": "<title>Other</title>Another page",
        "/article": """
        <title>Article</title><link rel=stylesheet href=/style/fresh/article><script>window.runs = 1; localStorage.visits = +(localStorage.visits ?? 0) + 1</script>
        <input id=name>\((0..<10).map { "<img src=/image/fresh/article-\($0)>" }.joined())\(blocks(60))
        """,
        "/app-fresh": app("fresh"),
        "/app-no-store": app("no-store"),
        "/drawn": "<title>Drawn</title><script>window.runs = 1</script><canvas id=c width=200 height=100></canvas>\(blocks(10))",
    ]
}
