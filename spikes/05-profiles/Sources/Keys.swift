import WebKit

/// Pages can keep encryption keys in IndexedDB. WebKit locks those with a master key, by default one from the login
/// keychain. Is the app asked for it once for each profile, and what if the answer changes?
@MainActor enum Keys {
    /// Every question from WebKit, by profile.
    static var asked: [String] = []
    /// Added to the key, to try a wrong one.
    static var twist: UInt8 = 0

    /// 16 bytes, always the same for a profile. A real app would make them at random and keep them with the profile.
    static func master(_ store: WKWebsiteDataStore) -> Data {
        asked.append(store.identifier.map { "profile \($0.uuidString.suffix(1))" } ?? "private")
        let id = (store.identifier ?? Profile.c).uuid
        return withUnsafeBytes(of: id) { Data($0.map { $0 ^ twist }) }
    }

    static let make = """
    const key = await crypto.subtle.generateKey({name: 'AES-GCM', length: 256}, false, ['encrypt', 'decrypt']), iv = new Uint8Array(12);
    const secret = await crypto.subtle.encrypt({name: 'AES-GCM', iv}, key, new TextEncoder().encode(mark));
    return await new Promise((done, failed) => {
      const open = indexedDB.open('keys', 1);
      open.onupgradeneeded = () => open.result.createObjectStore('keys');
      open.onerror = () => done('error: ' + open.error);
      open.onsuccess = () => {
        const t = open.result.transaction('keys', 'readwrite');
        t.objectStore('keys').put({key, secret}, 'mine');
        t.oncomplete = () => { open.result.close(); done('stored') }; t.onabort = () => done('aborted: ' + t.error);
      };
    });
    """
    static let use = """
    const kept = await new Promise(done => {
      const open = indexedDB.open('keys', 1);
      open.onupgradeneeded = () => open.transaction.abort();
      open.onerror = () => done('nothing stored');
      open.onsuccess = () => { const g = open.result.transaction('keys').objectStore('keys').get('mine'); g.onsuccess = () => { open.result.close(); done(g.result) }; g.onerror = () => done('error: ' + g.error) };
    });
    if (!kept?.key) return 'no key: ' + JSON.stringify(kept ?? null);
    return new TextDecoder().decode(await crypto.subtle.decrypt({name: 'AES-GCM', iv: new Uint8Array(12)}, kept.key, kept.secret));
    """

    static func check() async {
        let site = Site()
        await site.start()
        await Profile.reset()
        for mode in ["make", "use", "wrong", "use"] { _ = await Relaunch.step("keys", mode) }
        await Profile.reset()
    }
    static func step(_ args: [String]) async {
        if args[0] == "wrong" { twist = 1 }
        print("\n\(args[0] == "make" ? "storing a key" : args[0] == "use" ? "after a restart, same master keys" : "after a restart, other master keys")")
        for (name, store) in [("A", WKWebsiteDataStore(forIdentifier: Profile.a)), ("B", WKWebsiteDataStore(forIdentifier: Profile.b)), ("private", .nonPersistent())] {
            for tab in 1...2 {
                asked = []
                let page = Page(store)
                await page.load("/other")
                let answer = await page.js(args[0] == "make" && tab == 1 ? make : use, ["mark": "secret-\(name)"])
                print("  \(name), tab \(tab): \(answer ?? "nothing"); asked for: \(asked)")
            }
        }
    }
}
