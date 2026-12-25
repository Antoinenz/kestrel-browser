import WebKit

@MainActor enum Isolation {
    /// Leaves a mark in every kind of storage a page has.
    static let write = """
    document.cookie = `js_lasting=${mark}; max-age=86400; path=/`;
    document.cookie = `js_session=${mark}; path=/`;
    await fetch('/set-cookies?mark=' + mark);
    localStorage.mark = mark;
    sessionStorage.mark = mark;
    await new Promise((done, failed) => {
      const open = indexedDB.open('box', 1);
      open.onupgradeneeded = () => open.result.createObjectStore('things');
      open.onerror = () => failed(open.error);
      open.onsuccess = () => {
        const t = open.result.transaction('things', 'readwrite');
        t.objectStore('things').put(mark, 'mark');
        t.oncomplete = () => { open.result.close(); done() };
      };
    });
    await (await caches.open('box')).put('/boxed', new Response(mark));
    await navigator.serviceWorker.register('/worker.js?mark=' + mark);
    await navigator.serviceWorker.ready;
    try {
      const file = await (await (await navigator.storage.getDirectory()).getFileHandle('mark', {create: true})).createWritable();
      await file.write(mark);
      await file.close();
    } catch (e) { return 'all but files: ' + e }
    return 'ok';
    """
    /// Reads every mark back. "-" means nothing there.
    static let read = """
    const seen = {}, sent = await (await fetch('/see-cookies')).text();
    for (const name of ['js_lasting', 'js_session', 'http_lasting', 'http_session'])
      seen[name] = sent.match(new RegExp(name + '=([^;]*)'))?.[1] ?? '-';
    seen.localStorage = localStorage.mark ?? '-';
    seen.sessionStorage = sessionStorage.mark ?? '-';
    seen.indexedDB = !(await indexedDB.databases()).some(d => d.name === 'box') ? '-' : await new Promise(done => {
      const open = indexedDB.open('box', 1);
      open.onsuccess = () => { const g = open.result.transaction('things').objectStore('things').get('mark'); g.onsuccess = () => { open.result.close(); done(g.result ?? '-') } };
      open.onerror = () => done('error');
    });
    seen.cacheStorage = await (await caches.match('/boxed'))?.text() ?? '-';
    seen.files = await navigator.storage.getDirectory().then(d => d.getFileHandle('mark')).then(f => f.getFile()).then(f => f.text()).catch(() => '-');
    const workers = await navigator.serviceWorker.getRegistrations();
    if (workers.length && !navigator.serviceWorker.controller) await new Promise(r => { navigator.serviceWorker.oncontrollerchange = r; setTimeout(r, 1000) });
    seen.serviceWorker = workers.length ? (await (await fetch('/who')).text()) : '-';
    return seen;
    """
    static let order = ["js_lasting", "js_session", "http_lasting", "http_session", "localStorage", "sessionStorage", "indexedDB", "cacheStorage", "files", "serviceWorker", "channel"]

    static func table(_ rows: [(String, [String: String])]) {
        print("  " + "".padding(toLength: 16, withPad: " ", startingAt: 0) + rows.map { $0.0.padding(toLength: 14, withPad: " ", startingAt: 0) }.joined())
        for key in order where rows.contains(where: { $0.1[key] != nil }) {
            print("  " + key.padding(toLength: 16, withPad: " ", startingAt: 0) + rows.map { ($0.1[key] ?? "").padding(toLength: 14, withPad: " ", startingAt: 0) }.joined())
        }
    }
    static func marks(_ page: Page) async -> [String: String] {
        let seen = await page.js(read)
        return seen as? [String: String] ?? ["js_lasting": "\(seen ?? "nil")"]
    }

    static func check() async {
        let site = Site()
        await site.start()
        await Profile.reset()
        let a = WKWebsiteDataStore(forIdentifier: Profile.a), b = WKWebsiteDataStore(forIdentifier: Profile.b), hidden = WKWebsiteDataStore.nonPersistent()
        let stores: [(String, WKWebsiteDataStore)] = [
            ("A", a), ("A again", a), ("B", b), ("private", hidden), ("private again", hidden), ("private 2", .nonPersistent()), ("default", .default()),
        ]
        var pages: [(String, Page)] = []
        for (name, store) in stores {
            let page = Page(store)
            await page.load("/other")
            if let failure = page.failure { print("\(name): \(failure)") }
            await page.js("window.heard = '-'; new BroadcastChannel('all').onmessage = e => { heard = e.data }")
            pages.append((name, page))
        }
        // Before any service worker exists, because pages with one do not use the HTTP cache (see --check-cache).
        for round in 1...2 {
            var line: [String] = []
            for (name, page) in pages { line.append("\(name) \(await page.js("return await (await fetch('/data/fresh/shared')).text()") ?? "-")") }
            print("HTTP cache, round \(round), number of the answer: \(line.joined(separator: ", "))")
        }
        for (writer, mark) in [(0, "mark-a"), (3, "mark-private")] {
            print("\n\(pages[writer].0) writes: \(await pages[writer].1.js(write, ["mark": mark]) ?? "nothing")")
            await pages[writer].1.js("new BroadcastChannel('all').postMessage(mark)", ["mark": mark])
            await wait(500)
            var rows: [(String, [String: String])] = []
            for (name, page) in pages {
                var seen = await marks(page)
                seen["channel"] = await page.js("return heard") as? String
                rows.append((name, seen))
            }
            table(rows)
        }
        print("\nprocesses: \(Processes.line())")
        await wait(1000)
        print("files holding A's mark:"); Disk.containing("mark-a").forEach { print("  \($0)") }
        print("files holding the private mark: \(Disk.containing("mark-private"))")
    }
}
