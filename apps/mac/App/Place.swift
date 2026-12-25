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
    const inner = e?.scrollTop ?? 0;
    const pathOf = e => { const path = []; for (; e?.parentElement; e = e.parentElement) path.unshift([...e.parentElement.children].indexOf(e)); return path };
    const fields = (globalThis.typed ?? []).map(r => r.deref()).filter(f => f?.isConnected && (f.value ?? f.textContent ?? '').trim());
    const typed = fields.length > 0;
    const secret = f => f.type === 'password' || /^(cc-|one-time|current-p|new-p)/.test(f.autocomplete ?? '');
    const texts = fields.filter(f => !secret(f)).map(f => ({ path: pathOf(f), tag: f.tagName, text: (f.value ?? f.innerText).slice(0, 100000) }));
    const media = [...document.querySelectorAll('video,audio')].find(m => m.paused && !m.ended && m.currentTime > 5 && isFinite(m.duration));
    return { x: scrollX, y: scrollY, inner, path: pathOf(e), typed, texts, media: media?.currentTime ?? 0 };
    """
    /// Runs in every page and remembers which fields the user typed in. A frame inside the page only reports that it
    /// happened (0). The page itself reports typing and scrolling (1), so there is a recent `Place` if it crashes.
    nonisolated static let watch = """
    const seen = new WeakSet(), tell = n => webkit.messageHandlers.touched.postMessage(n);
    globalThis.typed = [];
    let timer = 0;
    const changed = () => timer ||= setTimeout(() => { timer = 0; tell(1) }, 1000);
    addEventListener('input', e => {
      if (!e.isTrusted) return;
      const field = e.composedPath()[0], isNew = !seen.has(field);
      seen.add(field);
      if (window !== top) { if (isNew) tell(0); return }
      if (isNew) typed.push(new WeakRef(field));
      changed();
    }, true);
    if (window === top) addEventListener('scrollend', changed, true);
    """
    nonisolated private static let tools = """
    const frame = () => new Promise(r => requestAnimationFrame(r));
    const box = () => path.reduce((e, i) => e?.children[i], document.documentElement);
    const there = () => path.length ? Math.abs((box()?.scrollTop ?? -9) - inner) < 2 : Math.abs(scrollY - y) < 2 && Math.abs(scrollX - x) < 2;
    const go = () => { if (path.length) { const b = box(); if (b) b.scrollTop = inner } else scrollTo({ left: x, top: y, behavior: 'instant' }) };

    """
    /// Many sites load their content late, or scroll to the top themselves once they start. So the old place is
    /// kept until three seconds after loading, or until the reader does something. Only time in which the page is
    /// drawn counts, because a page can also wake behind other windows.
    nonisolated static let hold = tools + """
    let done = false, seen = 0, end = 15000, last = performance.now(), player;
    const rewind = () => {
      player = [...document.querySelectorAll('video,audio')].find(m => m.readyState >= 1 && m.duration > media);
      if (player) player.currentTime = media;
    };
    for (const e of ['wheel', 'pointerdown', 'keydown', 'touchstart']) addEventListener(e, () => done = true, { capture: true, once: true, passive: true });
    while (!done && seen < end) {
      if (document.readyState === 'complete' && end === 15000) end = Math.min(14999, seen + 3000);
      if (document.readyState !== 'loading' && !there()) go();
      if (media && !player) rewind();
      await frame();
      const now = performance.now();
      seen += Math.min(now - last, 100);
      last = now;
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
    /// Puts back what was typed when a page crashed. WebKit only knows the text from when the page was last left.
    nonisolated static let retype = """
    const frame = () => new Promise(r => requestAnimationFrame(r));
    while (document.readyState !== 'complete') await frame();
    for (const { path, tag, text } of texts) {
      const field = path.reduce((e, i) => e?.children[i], document.documentElement);
      if (field?.tagName !== tag || (field.value ?? field.innerText) === text) continue;
      if ('value' in field) field.value = text; else if (field.isContentEditable) field.innerText = text; else continue;
      field.dispatchEvent(new Event('input', { bubbles: true }));
    }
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
