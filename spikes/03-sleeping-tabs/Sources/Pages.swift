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
        "/other": "<title>Other</title><style>body{margin:0;background:#0a7a4a;color:#fff;font:40px system-ui;padding:40px}</style>Another page",
    ]

    func start() async -> URL {
        listener.newConnectionHandler = { c in
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let body = Self.pages[path].map { Data($0.utf8) }
                let head = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body?.count ?? 0)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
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
