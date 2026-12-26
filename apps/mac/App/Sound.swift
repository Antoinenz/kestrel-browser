import WebKit

/// Which tabs can be heard. WebKit only offers this to its own apps, so without it there are no signs and nothing to choose.
extension Tab {
    enum Sound { case none, playing, muted }
    /// For the sign in the strip.
    var sound: Sound { isSilent ? .muted : isHeard ? .playing : .none }
    /// By itself or with its whole site.
    var isSilent: Bool { isMuted || hasMutedSite }
    var hasMutedSite: Bool {
        guard let muted = owner?.profile.mutedSites, !muted.isEmpty, let host = url?.host() else { return false }
        return muted.contains(host)
    }
    static let canMute = WKWebView.instancesRespond(to: Selector(("_setPageMuted:"))) && WKWebView.instancesRespond(to: Selector(("_mediaMutedState")))

    /// Tells WebKit, if there is something to tell. It keeps this for all pages in the web view.
    func hush() {
        guard Self.canMute, let view = webView, let state = view.value(forKey: "_mediaMutedState") as? UInt else { return }
        // The first bit is sound. The others are the camera and the microphone.
        let new = isSilent ? state | 1 : state & ~1
        if new != state { view.setValue(new, forKey: "pageMuted") }
    }
}

extension BrowserWindow {
    func mute(_ tab: Tab, _ isMuted: Bool) {
        tab.isMuted = isMuted
        tab.hush()
        soundChanged(tab)
    }
    /// All its tabs in this profile, now and later.
    func muteSite(_ host: String, _ isMuted: Bool) {
        if isMuted { profile.mutedSites.insert(host) } else { profile.mutedSites.remove(host) }
        for window in session.windows where window.profile === profile {
            for tab in window.tabs where tab.url?.host() == host {
                tab.hush()
                window.soundChanged(tab)
            }
        }
    }
    /// A click on the speaker. What is silent can be heard again, whatever the reason was.
    func toggleSound(_ tab: Tab) {
        if tab.hasMutedSite, let host = tab.url?.host() {
            tab.isMuted = false
            muteSite(host, false)
        } else { mute(tab, !tab.isMuted) }
    }
    func soundChanged(_ tab: Tab) {
        guard tabs.contains(tab) else { return }
        profile.extensions?.controller.didChangeTabProperties([.muted, .playingAudio], for: tab)
        strip.reload()
    }
}

/// Hears of changes to a property that Swift does not know.
final class Watch: NSObject {
    private let object: NSObject, key: String, changed: () -> Void
    /// Nothing if there is no such property.
    init?(_ object: NSObject, _ key: String, _ changed: @escaping () -> Void) {
        guard object.responds(to: Selector(key)) else { return nil }
        (self.object, self.key, self.changed) = (object, key, changed)
        super.init()
        object.addObserver(self, forKeyPath: key, context: nil)
    }
    isolated deinit { object.removeObserver(self, forKeyPath: key) }
    override nonisolated func observeValue(forKeyPath path: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        MainActor.assumeIsolated { changed() }
    }
}
