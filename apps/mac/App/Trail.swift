import AppKit

/// What was clicked and what went wrong lately, for a report about a problem. Only in memory, and only words from the
/// code: the types let no title, name or address in.
enum Trail {
    private struct Step { var time: Date, times = 1; let what: String }
    private static var steps: [Step] = []

    static func add(_ what: StaticString) { put("\(what)") }
    /// Domain and number of an error. Its text can name a site or a file.
    static func add(_ what: StaticString, _ error: any Error) { put("\(what): \((error as NSError).domain) \((error as NSError).code)") }
    /// A button or a menu item, by the name of the method it calls.
    static func add(action: Selector) { put(NSStringFromSelector(action).split(separator: ":").first.map(String.init) ?? "") }
    /// A menu item that has no method of its own, by its place in the code.
    static func add(file: StaticString, line: UInt) { put("menu item \("\(file)".split(separator: "/").last?.dropLast(6) ?? "") \(line)") }

    private static func put(_ what: String) {
        if let last = steps.last, last.what == what { return steps[steps.count - 1] = Step(time: .now, times: last.times + 1, what: what) }
        steps.append(Step(time: .now, what: what))
        if steps.count > 80 { steps.removeFirst(20) }
    }
    static func forget() { steps = [] }

    /// The last ones, with how long ago they were.
    static func lines(_ most: Int = 50) -> [String] {
        steps.suffix(most).map { step in
            let ago = Int(-step.time.timeIntervalSinceNow)
            return String(format: "-%d:%02d  %@%@", ago / 60, ago % 60, step.what, step.times > 1 ? " ×\(step.times)" : "")
        }
    }
}
