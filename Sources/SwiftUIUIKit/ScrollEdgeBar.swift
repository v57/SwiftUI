#if os(iOS)
import UIKit
import _SwiftUICore

/// A bar that content scrolls under: UIKit fades the content there (iOS 26). It needs the scroll view, which may come
/// later or change with the screen, so the bars look for theirs after scroll views come and go.
@MainActor
final class ScrollEdgeBar {
    private weak var view: UIView?
    let edge: Edge
    private var interaction: (any UIInteraction)?
    private weak var scroller: UIView?
    /// A bar with a title has an edge, one of only buttons doesn't.
    var hasWords = false { didSet { if hasWords != oldValue { (scroller as? ScrollNodeView)?.isUnderWords = hasWords } } }

    init(view: UIView, edge: Edge) {
        self.view = view
        self.edge = edge
        guard #available(iOS 26.0, *) else { return }
        Self.all.append(Reference(bar: self))
        Self.connectSoon()
    }

    isolated deinit {
        if let interaction { view?.removeInteraction(interaction) }
    }

    private struct Reference { weak var bar: ScrollEdgeBar? }
    private static var all: [Reference] = []
    private static var isScheduled = false

    /// The scroll view may have no frame yet: a bar without one looks again a few times.
    static func connectSoon(retries: Int = 4) {
        remainingRetries = max(remainingRetries, retries)
        guard !isScheduled, !all.isEmpty else { return }
        schedule(after: 0)
    }

    private static var remainingRetries = 0

    private static func schedule(after delay: Double) {
        isScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            isScheduled = false
            all.removeAll { $0.bar == nil }
            for reference in all { reference.bar?.connect() }
            guard remainingRetries > 0, all.contains(where: { $0.bar?.scroller == nil }) else { return remainingRetries = 0 }
            remainingRetries -= 1
            schedule(after: 0.3)
        }
    }

    private func connect() {
        guard #available(iOS 26.0, *), let view, view.window != nil, let host = view.graphHost else { return }
        var container = view.superview, found: UIView?
        while let current = container, current !== host, found == nil {
            found = host.scrollView(at: edge, of: view, in: current)
            container = current.superview
        }
        guard found !== scroller else { return }
        scroller = found
        if edge == .top { (found as? ScrollNodeView)?.isUnderWords = hasWords }
        // A new one for each: with another scroll view, an old one still goes by the first.
        if let interaction { view.removeInteraction(interaction) }
        interaction = nil
        guard let scrollView = (found as? ScrollNodeView)?.nativeScrollView ?? found as? UIScrollView else { return }
        let interaction = UIScrollEdgeElementContainerInteraction()
        let leftToRight = view.effectiveUserInterfaceLayoutDirection == .leftToRight
        interaction.edge = switch edge {
        case .top: .top
        case .bottom: .bottom
        case .leading: leftToRight ? .left : .right
        case .trailing: leftToRight ? .right : .left
        }
        interaction.scrollView = scrollView
        view.addInteraction(interaction)
        self.interaction = interaction
    }
}
#endif
