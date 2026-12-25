import Foundation

/// Where the reader was. WebKit restores the page's own scrolling, but not that of a box inside it, which is
/// how most web apps scroll. The box is found again by its position among its parents' children.
struct Place: Codable {
    var x = 0.0, y = 0.0, inner = 0.0
    /// Seconds into a video or recording that was paused partway.
    var media = 0.0
    var path: [Int] = []

    nonisolated static let twoFrames = "for (let i = 0; i < 2; i++) await new Promise(r => requestAnimationFrame(r))"
    nonisolated static let find = """
    let e = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
    while (e && !(e.scrollTop > 0 && e !== document.scrollingElement)) e = e.parentElement;
    const path = [], inner = e?.scrollTop ?? 0;
    for (; e?.parentElement; e = e.parentElement) path.unshift([...e.parentElement.children].indexOf(e));
    const typed = (globalThis.typed ?? []).some(r => { const f = r.deref(); return f?.isConnected && (f.value ?? f.textContent ?? '').trim() });
    const media = [...document.querySelectorAll('video,audio')].find(m => m.paused && !m.ended && m.currentTime > 5 && isFinite(m.duration));
    return { x: scrollX, y: scrollY, inner, path, typed, media: media?.currentTime ?? 0 };
    """
    /// Runs in every page and remembers which fields the user typed in. A frame inside the page only reports that it happened.
    nonisolated static let watchTyping = """
    const seen = new WeakSet();
    globalThis.typed = [];
    addEventListener('input', e => {
      const field = e.composedPath()[0];
      if (!e.isTrusted || seen.has(field)) return;
      seen.add(field);
      if (window === top) typed.push(new WeakRef(field)); else webkit.messageHandlers.typed.postMessage(0);
    }, true);
    """
    nonisolated private static let tools = """
    const frame = () => new Promise(r => requestAnimationFrame(r));
    const box = () => path.reduce((e, i) => e?.children[i], document.documentElement);
    const there = () => path.length ? Math.abs((box()?.scrollTop ?? -9) - inner) < 2 : Math.abs(scrollY - y) < 2 && Math.abs(scrollX - x) < 2;
    const go = () => { if (path.length) { const b = box(); if (b) b.scrollTop = inner } else scrollTo({ left: x, top: y, behavior: 'instant' }) };

    """
    /// Many sites load their content late, or scroll to the top themselves once they start. So the old place is
    /// kept until three seconds after loading, or until the reader does something.
    nonisolated static let hold = tools + """
    let done = false, end = Infinity, player;
    const rewind = () => {
      player = [...document.querySelectorAll('video,audio')].find(m => m.readyState >= 1 && m.duration > media);
      if (player) player.currentTime = media;
    };
    for (const e of ['wheel', 'pointerdown', 'keydown', 'touchstart']) addEventListener(e, () => done = true, { capture: true, once: true, passive: true });
    while (!done && performance.now() < Math.min(end, 15000)) {
      if (document.readyState === 'complete' && end === Infinity) end = performance.now() + 3000;
      if (document.readyState !== 'loading' && !there()) go();
      if (media && !player) rewind();
      await frame();
    }
    """
    /// Done when the page has painted at the old place, or a second after it has loaded without getting there.
    nonisolated static let restore = tools + """
    let late = 0;
    while (document.readyState === 'loading' || !there()) {
      if (document.readyState === 'complete' && (late ||= performance.now() + 1000) <= performance.now()) break;
      await frame();
    }
    await frame(); await frame();
    """
    var arguments: [String: Any] { ["x": x, "y": y, "inner": inner, "path": path, "media": media] }
}

/// What is kept of a page while its web view is gone, also on disk.
struct SavedPage: Codable {
    var url: URL
    /// WebKit's own record of the history list, the scroll position and what was typed into forms.
    var session: Data?
    /// Unknown when the page's process died before anyone asked.
    var place: Place?
    var zoom: CGFloat = 1

    var data: Data? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(self)
    }
    init(url: URL, session: Data? = nil, place: Place? = nil, zoom: CGFloat = 1) {
        (self.url, self.session, self.place, self.zoom) = (url, session, place, zoom)
    }
    init?(_ data: Data) {
        guard let page = try? PropertyListDecoder().decode(SavedPage.self, from: data) else { return nil }
        self = page
    }
}
