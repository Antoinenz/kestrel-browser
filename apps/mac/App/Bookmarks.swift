import BrowserCore

/// A folder of bookmarks. The outermost one has no name.
nonisolated struct Shelf {
    let path: String
    private(set) var folders: [Shelf] = []
    let pages: [KeptPage]

    var name: String { Self.names(path).last ?? "" }
    static func names(_ path: String) -> [String] { path.split(separator: "\n").map(String.init) }
    /// The path of a folder with this name in another.
    static func join(_ path: String, _ name: String) -> String { path.isEmpty ? name : path + "\n" + name }
    static func parent(_ path: String) -> String { names(path).dropLast().joined(separator: "\n") }

    /// Folders and pages keep the order of the bookmarks.
    init(_ bookmarks: [KeptPage]) {
        var inside: [String: [String]] = [:], known: Set<String> = [""]
        for page in bookmarks {
            var path = page.folder
            while known.insert(path).inserted {
                let parent = Self.parent(path)
                inside[parent, default: []].append(path)
                path = parent
            }
        }
        self.init("", inside, Dictionary(grouping: bookmarks, by: \.folder))
    }
    private init(_ path: String, _ inside: [String: [String]], _ pages: [String: [KeptPage]]) {
        self.path = path
        self.pages = pages[path] ?? []
        folders = (inside[path] ?? []).map { Shelf($0, inside, pages) }
    }

    /// Everything in it and in its folders.
    var all: [KeptPage] { pages + folders.flatMap(\.all) }
}
