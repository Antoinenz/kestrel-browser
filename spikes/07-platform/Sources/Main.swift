import AppKit
import WebKit

/// Asks a page on a real https site what this app's WebKit can do. Loads nothing else and stays behind other windows.
@main struct Main {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { await probe(); exit(0) }
        app.run()
    }
}

/// WebKit encrypts the keys that pages store with one key of the app. Left alone it keeps that in the keychain,
/// which asks for the user's password after every build that is not signed with the same certificate.
@MainActor final class KeyGiver: NSObject, WKNavigationDelegate {
    var asked = 0
    @objc(_webCryptoMasterKeyForWebView:completionHandler:)
    func masterKey(for view: WKWebView, done: @escaping (Data?) -> Void) { asked += 1; done(Data(repeating: 7, count: 16)) }
}

@MainActor func probe() async {
    let giver = KeyGiver()
    let c = WKWebViewConfiguration()
    c.websiteDataStore = .nonPersistent()
    c.preferences.isElementFullscreenEnabled = true
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), configuration: c)
    let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = view
    window.orderBack(nil)
    view.navigationDelegate = giver
    view.load(URLRequest(url: URL(string: "https://example.com/")!))
    repeat { try? await Task.sleep(for: .milliseconds(200)) } while view.isLoading
    do {
        let answer = try await view.callAsyncJavaScript(script, contentWorld: .page) as? [[String]] ?? []
        for line in answer { print(line[0].padding(toLength: 44, withPad: " ", startingAt: 0) + line[1]) }
        print("our own master key was asked for \(giver.asked) times")
    } catch { print(error) }
}

let script = #"""
const found = [];
const add = async (name, test) => {
    let result;
    try { result = await Promise.race([test(), new Promise(r => setTimeout(() => r('no answer'), 5000))]); } catch (e) { result = 'error: ' + e.name; }
    found.push([name, String(result)]);
};
const drm = (system, type) => async () => {
    const access = await navigator.requestMediaKeySystemAccess(system, [{ initDataTypes: ['sinf', 'cenc', 'skd'], videoCapabilities: [{ contentType: type }] }]);
    await access.createMediaKeys();
    return true;
};
const avc = 'video/mp4; codecs="avc1.640028"';
await add('user agent', () => navigator.userAgent);
await add('FairPlay (com.apple.fps)', drm('com.apple.fps', avc));
await add('Widevine', drm('com.widevine.alpha', avc));
await add('Apple Pay: ApplePaySession', () => typeof ApplePaySession);
await add('Apple Pay: can pay', () => ApplePaySession.canMakePayments());
await add('passkeys: PublicKeyCredential', () => typeof PublicKeyCredential);
await add('passkeys: this Mac can check the user', () => PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable());
await add('notifications: Notification', () => typeof Notification);
await add('push: PushManager', () => typeof PushManager);
await add('service workers', () => 'serviceWorker' in navigator);
await add('full screen for elements', () => document.fullscreenEnabled ?? document.webkitFullscreenEnabled);
await add('picture in picture', () => document.pictureInPictureEnabled);
await add('camera and microphone', () => typeof navigator.mediaDevices?.getUserMedia);
await add('screen sharing', () => typeof navigator.mediaDevices?.getDisplayMedia);
await add('WebRTC', () => typeof RTCPeerConnection);
await add('WebGL 2', () => !!document.createElement('canvas').getContext('webgl2'));
await add('WebGPU', async () => !!(await navigator.gpu?.requestAdapter()));
await add('WebCodecs', () => typeof VideoDecoder);
await add('storing a page\'s encryption key', async () => {
    const key = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, false, ['encrypt']);
    const db = await new Promise((yes, no) => { const r = indexedDB.open('keys', 1); r.onupgradeneeded = () => r.result.createObjectStore('k'); r.onsuccess = () => yes(r.result); r.onerror = no; });
    const run = (mode, act) => new Promise((yes, no) => { const r = act(db.transaction('k', mode).objectStore('k')); r.onsuccess = () => yes(r.result); r.onerror = () => no(r.error); });
    await run('readwrite', s => s.put(key, 'a'));
    return (await run('readonly', s => s.get('a')))?.type ?? 'lost';
});
await add('share sheet', () => typeof navigator.share);
await add('clipboard', () => typeof navigator.clipboard?.writeText);
await add('files: private storage (OPFS)', () => typeof navigator.storage?.getDirectory);
await add('files: open and save pickers', () => typeof showOpenFilePicker);
await add('speech recognition', () => typeof (window.SpeechRecognition ?? window.webkitSpeechRecognition));
await add('view transitions', () => typeof document.startViewTransition);
for (const [name, type] of [['H.264', avc], ['HEVC', 'video/mp4; codecs="hvc1.1.6.L120.90"'], ['VP9', 'video/webm; codecs="vp09.00.40.08"'],
    ['AV1', 'video/mp4; codecs="av01.0.08M.08"'], ['Opus', 'audio/webm; codecs="opus"'], ['Dolby Atmos (E-AC-3)', 'audio/mp4; codecs="ec-3"']])
    await add('streams ' + name, async () => {
        const kind = type.startsWith('video') ? 'video' : 'audio';
        const about = kind === 'video' ? { contentType: type, width: 1920, height: 1080, bitrate: 5e6, framerate: 30 } : { contentType: type, channels: '2', bitrate: 128000, samplerate: 48000 };
        const info = await navigator.mediaCapabilities.decodingInfo({ type: 'media-source', [kind]: about });
        return info.supported ? 'yes' + (info.powerEfficient ? ', in hardware' : ', in software') : 'no';
    });
return found;
"""#
