#if os(Linux)
import Foundation
import CGtk3

/// Main-loop stalls and frame times for script mode (`perf …`), measured as PerfProbe measures the Mac apps:
///
///     perf start [ms]              starts measuring; a stall is a main-loop gap over ms (default 8.3)
///     perf report <label>          prints `[perf] <label>: …` and starts over
///     perf launch                  prints the time since the process started (the window is up when the script runs)
///     scrollrun <x> <y> <dy> <n> [ms]   n wheel events of dy over a point, one every ms (default 8), then waits
///
/// Stalls: a heartbeat at the main loop's highest priority every 2 ms; a gap over the threshold means the main thread
/// was busy that long. Frames: the window's frame clock, from before-paint to after-paint (a frame's update, layout and
/// paint; GTK 3 emits flush-events only when asked), and the gaps between frames painted less than 250 ms apart.
@MainActor
enum GtkPerf {
    private static var threshold = 8.3
    private static var heartbeat: guint = 0
    private static var lastBeat = 0.0
    private static var stalls: [Double] = []
    private static var frameWork: [Double] = []
    private static var frameGaps: [Double] = []
    private static var frameStart = 0.0
    private static var lastPaint = 0.0
    private static var startedAt = 0.0
    private static var clocks: Set<UnsafeMutableRawPointer> = []

    static func now() -> Double { Double(g_get_monotonic_time()) / 1000 }

    static func start(threshold: Double?, clock: UnsafeMutableRawPointer?) {
        if let threshold { self.threshold = threshold }
        reset()
        if heartbeat == 0 {
            let beat: @convention(c) (gpointer?) -> gboolean = { _ in
                MainActor.assumeIsolated { GtkPerf.beat() }
                return 1
            }
            heartbeat = g_timeout_add_full(G_PRIORITY_HIGH, 2, beat, nil, nil)
        }
        watch(clock)
    }

    /// Follows a window's frame clock (each window has its own).
    static func watch(_ clock: UnsafeMutableRawPointer?) {
        guard let clock, !clocks.contains(clock) else { return }
        clocks.insert(clock)
        let flush: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, _ in
            MainActor.assumeIsolated { GtkPerf.frameStart = GtkPerf.now() }
        }
        let painted: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, _ in
            MainActor.assumeIsolated { GtkPerf.painted() }
        }
        _ = connect(clock, "before-paint", nil, flush)
        _ = connect(clock, "after-paint", nil, painted)
    }

    private static func beat() {
        let t = now()
        if lastBeat > 0, t - lastBeat > threshold { stalls.append(t - lastBeat) }
        lastBeat = t
    }

    private static func painted() {
        let t = now()
        if frameStart > 0 { frameWork.append(t - frameStart) }
        if lastPaint > 0, t - lastPaint < 250 { frameGaps.append(t - lastPaint) }
        lastPaint = t
        frameStart = 0
    }

    static func reset() {
        stalls = []
        frameWork = []
        frameGaps = []
        lastBeat = now()
        lastPaint = 0
        startedAt = now()
    }

    static func report(_ label: String) -> String {
        func percentile(_ values: [Double], _ p: Double) -> Double {
            guard !values.isEmpty else { return 0 }
            let sorted = values.sorted()
            return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
        }
        func ms(_ value: Double) -> String { String(format: "%.1f", value) }
        let elapsed = now() - startedAt
        let worst = stalls.sorted(by: >).prefix(8).map(ms).joined(separator: " ")
        var line = "\(label): \(ms(elapsed)) ms, stalls \(stalls.count) (\(ms(stalls.reduce(0, +))) ms, worst [\(worst)])"
        if !frameWork.isEmpty {
            line += "; frames \(frameWork.count) work p50 \(ms(percentile(frameWork, 0.5))) p95 \(ms(percentile(frameWork, 0.95)))"
            line += " max \(ms(frameWork.max() ?? 0)), over 8.3 \(frameWork.filter { $0 > 8.3 }.count)"
            line += ", over 16.7 \(frameWork.filter { $0 > 16.7 }.count)"
        }
        if !frameGaps.isEmpty {
            let fps = 1000 / (frameGaps.reduce(0, +) / Double(frameGaps.count))
            line += "; gaps p50 \(ms(percentile(frameGaps, 0.5))) p95 \(ms(percentile(frameGaps, 0.95))) max \(ms(frameGaps.max() ?? 0)), \(Int(fps.rounded())) fps"
        }
        reset()
        return line
    }

    /// Milliseconds since the process started (/proc/self/stat's start time against /proc/uptime; 10 ms steps).
    static func sinceLaunch() -> Double? {
        guard let stat = try? String(contentsOfFile: "/proc/self/stat", encoding: .utf8),
            let uptime = try? String(contentsOfFile: "/proc/uptime", encoding: .utf8),
            let close = stat.lastIndex(of: ")")
        else { return nil }
        // Fields after the command name: state is field 3, starttime field 22.
        let fields = stat[stat.index(after: close)...].split(separator: " ")
        guard fields.count > 19, let start = Double(fields[19]),
            let up = Double(uptime.split(separator: " ").first ?? "")
        else { return nil }
        let ticks = Double(sysconf(Int32(_SC_CLK_TCK)))
        return (up - start / ticks) * 1000
    }

    // MARK: Scrolling

    private static var scrollLeft = 0
    private static var scrollEvent: (() -> Void)?

    /// Sends `count` scroll events through `send`, one every `interval` ms; returns how long that takes.
    static func scroll(count: Int, interval: Int, send: @escaping () -> Void) -> Int {
        scrollLeft = count
        scrollEvent = send
        let tick: @convention(c) (gpointer?) -> gboolean = { _ in
            MainActor.assumeIsolated {
                guard GtkPerf.scrollLeft > 0 else { return 0 }
                GtkPerf.scrollLeft -= 1
                GtkPerf.scrollEvent?()
                return GtkPerf.scrollLeft > 0 ? 1 : 0
            }
        }
        g_timeout_add_full(G_PRIORITY_DEFAULT, guint(max(1, interval)), tick, nil, nil)
        return count * interval + 300
    }

    /// Whether a scroll run is still sending.
    static var isScrolling: Bool { scrollLeft > 0 }
}
#endif
