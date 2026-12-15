import Foundation

// Timing, for finding what makes the window slow. Begin marks something the user did, such as
// switching pages; when the main thread next goes idle, everything drawn and worked out since
// is written to the log as one line, if it took long enough to notice.
enum Perf {
    private static var started: (label: String, at: CFAbsoluteTime)?
    private static var counts: [String: Int] = [:]
    private static var times: [String: Double] = [:]
    private static var observer: CFRunLoopObserver?

    // A view's body being worked out.
    static func count(_ name: String) {
        guard Thread.isMainThread, started != nil else { return }
        counts[name, default: 0] += 1
    }

    // Something worked out, and how long it took.
    @discardableResult
    static func measure<T>(_ name: String, _ work: () -> T) -> T {
        guard Thread.isMainThread, started != nil else { return work() }
        let t = CFAbsoluteTimeGetCurrent()
        let result = work()
        times[name, default: 0] += CFAbsoluteTimeGetCurrent() - t
        counts[name, default: 0] += 1
        return result
    }

    static func begin(_ label: String) {
        guard Thread.isMainThread else { return }
        if started == nil { counts = [:]; times = [:] }
        started = (label, CFAbsoluteTimeGetCurrent())
        guard observer == nil else { return }
        // Waits for the run loop to have nothing left to do: drawing included.
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
            Perf.settled()
        }
        observer = o
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
    }

    private static func settled() {
        guard let s = started else { return }
        let took = CFAbsoluteTimeGetCurrent() - s.at
        started = nil
        if let o = observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes); observer = nil }
        guard took > 0.5 else { return }        // only the slow ones, which are worth knowing about
        let drawn = counts.filter { times[$0.key] == nil }.sorted { $0.value > $1.value }
            .map { "\($0.key)×\($0.value)" }.joined(separator: " ")
        let worked = times.sorted { $0.value > $1.value }
            .map { "\($0.key) \(String(format: "%.0f", $0.value * 1000))ms×\(counts[$0.key] ?? 0)" }.joined(separator: ", ")
        Library.log("perf: \(s.label) took \(String(format: "%.2f", took))s | drawn: \(drawn) | worked: \(worked)")
    }
}
