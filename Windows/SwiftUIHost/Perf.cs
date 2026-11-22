using System.Diagnostics;
using System.Globalization;
using Microsoft.UI.Xaml.Media;

namespace SwiftUIHost;

/// <summary>
/// Frame times for script mode (`perf start [ms]`, `perf report &lt;label&gt;`, `perf launch`, `scrollrun &lt;dy&gt;
/// &lt;n&gt; [ms]`), as PerfProbe measures the Mac apps and GtkPerf the Linux ones. While measuring, a
/// CompositionTarget.Rendering handler runs on the UI thread every frame; a gap between two frames over the threshold
/// (default 25 ms, one and a half frames at 60 Hz) is a stall: the UI thread, which runs the app's Swift code too, was
/// busy that long.
/// </summary>
static class Perf
{
    static readonly Stopwatch clock = Stopwatch.StartNew();
    static double threshold = 25;
    static double last, startedAt;
    static readonly List<double> gaps = new();
    static bool running;

    static double Now => clock.Elapsed.TotalMilliseconds;

    public static void Start(double? ms)
    {
        if (ms is { } value) threshold = value;
        Reset();
        last = 0;
        if (running) return;
        running = true;
        CompositionTarget.Rendering += (_, _) =>
        {
            var t = Now;
            if (last > 0) gaps.Add(t - last);
            last = t;
        };
    }

    /// Starts a new window of measurements; the last frame's time stays, so a stall that spans a report (the UI thread
    /// busy until the script's next command) counts in the window where its frame lands.
    static void Reset()
    {
        gaps.Clear();
        startedAt = Now;
    }

    static string Ms(double v) => v.ToString("0.0", CultureInfo.InvariantCulture);

    static double Percentile(List<double> sorted, double p) =>
        sorted.Count == 0 ? 0 : sorted[Math.Min(sorted.Count - 1, (int)((sorted.Count - 1) * p))];

    public static string Report(string label)
    {
        var elapsed = Now - startedAt;
        var stalls = gaps.Where(g => g > threshold).OrderByDescending(g => g).ToList();
        var sorted = gaps.OrderBy(g => g).ToList();
        var line = $"{label}: {Ms(elapsed)} ms, stalls {stalls.Count} ({Ms(stalls.Sum())} ms, worst [{string.Join(" ", stalls.Take(8).Select(Ms))}])";
        if (sorted.Count > 0)
            line += $"; frames {sorted.Count} gaps p50 {Ms(Percentile(sorted, 0.5))} p95 {Ms(Percentile(sorted, 0.95))} max {Ms(sorted[^1])}, {Math.Round(1000 / sorted.Average())} fps";
        Reset();
        return line;
    }

    public static string Launch() =>
        $"launch: {Ms((DateTime.Now - Process.GetCurrentProcess().StartTime).TotalMilliseconds)} ms since the process started";

    /// <summary>Scrolls the view's largest scroll view by dy, n times, one every ms; finishes when done.</summary>
    public static async Task ScrollRun(HostView view, double dy, int count, int interval)
    {
        var scroll = view.ScrollNodes().OrderByDescending(s => s.FrameWidth * s.FrameHeight).FirstOrDefault();
        if (scroll == null)
        {
            Console.Error.WriteLine("[script] scrollrun: no scroll view");
            return;
        }
        for (var i = 0; i < count; i++)
        {
            scroll.ScrollBy(dy);
            await Task.Delay(interval);
        }
    }
}
