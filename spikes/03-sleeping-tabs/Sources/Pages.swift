import CoreGraphics
import Foundation
import Network

/// Pages served from inside the app, so results do not depend on the internet.
final class PageServer {
    private let listener = try! NWListener(using: .tcp, on: .any)

    static let colours = "<style>body{font:16px system-ui;margin:0 auto;max-width:900px;padding:20px} .b{height:160px;border-radius:12px;margin:20px 0}</style>"
    /// One second of magenta.
    static let clip = "AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAOzbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAA+gAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAt10cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAA+gAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAEAAAAAoAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAPoAAAIAAABAAAAAAJVbWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAAAoAAAAKABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAACAG1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAcBzdGJsAAAAwHN0c2QAAAAAAAAAAQAAALBhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAEAAKABIAAAASAAAAAAAAAABFUxhdmM2My4yNC4xMDAgbGlieDI2NAAAAAAAAAAAAAAAGP//AAAANmF2Y0MBZAAK/+EAGWdkAAqs2UR/lwEQAAADABAAAAMBQPEiWWABAAZo6+PLIsD9+PgAAAAAEHBhc3AAAAABAAAAAQAAABRidHJ0AAAAAAAABUAAAAAAAAAAGHN0dHMAAAAAAAAAAQAAAAoAAAQAAAAAFHN0c3MAAAAAAAAAAQAAAAEAAABgY3R0cwAAAAAAAAAKAAAAAQAACAAAAAABAAAUAAAAAAEAAAgAAAAAAQAAAAAAAAABAAAEAAAAAAEAABQAAAAAAQAACAAAAAABAAAAAAAAAAEAAAQAAAAAAQAACAAAAAAcc3RzYwAAAAAAAAABAAAAAQAAAAoAAAABAAAAPHN0c3oAAAAAAAAAAAAAAAoAAAAoAAAADgAAAAwAAAAMAAAADAAAABQAAAAOAAAADAAAAAwAAAAUAAAAFHN0Y28AAAAAAAAAAQAAA+MAAABidWR0YQAAAFptZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAAC1pbHN0AAAAJal0b28AAAAdZGF0YQAAAAEAAAAATGF2ZjYzLjE2LjEwMAAAAAhmcmVlAAAAsG1kYXQAAAAkZYiEABH//ufj/AplzkcTfmmQI7lptdyoujXHtijNqS8fduE/AAAACkGaJGxBD/6qcrAAAAAIQZ5CeId/CvkAAAAIAZ5hdEN/DegAAAAIAZ5jakN/DekAAAAQQZpoSahBaJlMCHf//qnToQAAAApBnoZFESw7/wr5AAAACAGepXRDfw3pAAAACAGep2pDfw3oAAAAEEGaqUmoQWyZTAhv//6n7kA="
    static func blocks(_ n: Int) -> String {
        (0..<n).map { "<h2>Part \($0)</h2><p>\(String(repeating: "Some words about part \($0). ", count: 25))</p><div class=b style='background:hsl(\($0 * 47 % 360) 70% 55%)'></div>" }.joined()
    }
    static let pages: [String: String] = [
        "/article": "<title>Article</title>\(colours)<input id=name><textarea id=note></textarea>\(blocks(60))",
        "/heavy": "<title>Heavy</title>\(colours)<style>i{display:inline-block;width:14px;height:14px;margin:1px;border-radius:4px;box-shadow:0 1px 2px #0006}</style><div id=d></div><script>let h='';for(let i=0;i<30000;i++)h+=`<i style='background:hsl(${i%360} 60% 60%)'></i>`;d.innerHTML=h</script>\(blocks(20))",
        "/app": """
        <title>App</title>\(colours)<style>html,body{height:100%;margin:0;max-width:none;padding:0;background:#223}#s{height:100%;overflow:auto;color:#fff}</style><div id=s></div>
        <script>window.count=0;fetch('/data').then(r=>r.text()).then(t=>{s.innerHTML=t})</script>
        """,
        "/data": blocks(40),
        "/drawn": """
        <title>Drawn</title>\(colours)<style>canvas,video{width:200px;height:125px;margin:4px;background:#ccc}</style>
        <canvas id=a></canvas><canvas id=b></canvas><canvas id=m></canvas><video autoplay muted loop playsinline src="data:video/mp4;base64,\(clip)"></video>
        <p>2D, still WebGL, moving WebGL, video. A grey box is missing from the picture.</p>\(blocks(4))
        <script>const c=a.getContext('2d');c.fillStyle='rgb(0,90,255)';c.fillRect(0,0,400,250);
        const paint=(e,r,g,b)=>{const x=e.gl??=e.getContext('webgl');x.clearColor(r,g,b,1);x.clear(x.COLOR_BUFFER_BIT)};paint(b,1,.2,0);
        (function move(t){paint(m,0,.6+.05*Math.sin(t/300),.3);requestAnimationFrame(move)})(0)</script>
        """,
        "/typing": "<title>Typing</title>\(colours)<input id=field><div id=box contenteditable style='border:1px solid;min-height:60px'></div><iframe id=frame src=/field></iframe>",
        "/field": "<input id=field>",
        "/sound": "<title>Sound</title><audio id=sound loop src=/silence.wav></audio>",
        "/loud": "<title>Loud</title><audio id=sound autoplay loop src=/silence.wav></audio>",
        "/endless": "<title>Endless</title><p>Loading<img src=/never>",
        "/other": "<title>Other</title><style>body{margin:0;background:#0a7a4a;color:#fff;font:40px system-ui;padding:40px}</style>Another page",
    ]

    /// Twenty seconds of silence.
    static let wav: Data = {
        var d = Data("RIFF".utf8)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        put(UInt32(36 + 320_000)); d += Data("WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(8000)); put(UInt32(16000)); put(UInt16(2)); put(UInt16(16))
        d += Data("data".utf8); put(UInt32(320_000))
        return d + Data(count: 320_000)
    }()
    static let pdf: Data = {
        let d = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let c = CGContext(consumer: CGDataConsumer(data: d)!, mediaBox: &box, nil)!
        c.beginPDFPage(nil); c.fill(CGRect(x: 50, y: 50, width: 100, height: 100)); c.endPDFPage(); c.closePDF()
        return d as Data
    }()

    func start() async -> URL {
        listener.newConnectionHandler = { c in
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                if path == "/never" { return }
                let files = ["/silence.wav": ("audio/wav", Self.wav), "/file.pdf": ("application/pdf", Self.pdf)]
                var body = files[path]?.1 ?? Self.pages[path].map { Data($0.utf8) }
                let type = files[path]?.0 ?? "text/html; charset=utf-8"
                // Players ask for parts of a file, and cannot jump without getting them.
                var part = ""
                if let all = body, let range = request.firstMatch(of: #/bytes=(\d+)-(\d*)/#), let from = Int(range.1), from < all.count {
                    let to = min(Int(range.2) ?? all.count - 1, all.count - 1)
                    part = "Content-Range: bytes \(from)-\(to)/\(all.count)\r\n"
                    body = all.subdata(in: from..<to + 1)
                }
                let head = "HTTP/1.1 \(body == nil ? "404 Not Found" : part.isEmpty ? "200 OK" : "206 Partial Content")\r\nAccept-Ranges: bytes\r\n\(part)Content-Type: \(type)\r\nContent-Length: \(body?.count ?? 0)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                // The app's data is slow, like a real one.
                DispatchQueue.global().asyncAfter(deadline: .now() + (path == "/data" ? 0.3 : 0.02)) {
                    c.send(content: Data(head.utf8) + (body ?? Data()), completion: .contentProcessed { _ in c.cancel() })
                }
            }
        }
        await withCheckedContinuation { done in
            listener.stateUpdateHandler = { if case .ready = $0 { done.resume() } }
            listener.start(queue: .global())
        }
        return URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
    }
}
