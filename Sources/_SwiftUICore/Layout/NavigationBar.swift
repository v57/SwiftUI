import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Native navigation bars (iOS). A backend that has them (`RenderBackend.makeNavigationBar`) gives one to every outermost
// navigation container: a stack, a column of a split view, the stack in a sheet. The bar lies over what the container
// holds, which has the room below it, and shows the title, the items and the wishes about bars from inside it only: they
// don't reach the window or a container around. What an app lays over a container covers its bar.

/// What a container's bar shows.
public struct NavigationBarContents: Equatable {
    public var toolbar = WindowToolbar()
    public var title: String?
    public var subtitle: String?
    /// `toolbar(.hidden, for: .navigationBar)`
    public var isHidden = false
    public var isBackgroundHidden = false
    public init() {}
}

/// A container's native bar.
@MainActor
public protocol NavigationBarHost: AnyObject {
    /// The bar with what goes with it (a large title, a search field)
    var view: AnyObject { get }
    /// Lays the bar out and says how much of the container it takes.
    func layout(width: CGFloat) -> CGFloat
    func show(_ contents: NavigationBarContents)
    /// Set by core: the bar needs another height.
    var heightChanged: (@MainActor () -> Void)? { get set }
}

struct _NavigationBarSpace: ViewModifier {
    typealias Body = Never

    static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        guard inputs.providesNavigationBar, let safeArea = inputs.safeArea, let bar = inputs.host.renderer.backend.makeNavigationBar() else { return body(inputs) }
        // A view of its own, so the bar knows what is under it.
        var inputs = inputs
        inputs.render = inputs.makePlatformNode(content: inputs.constant(.effect(.group)))
        let whole = inputs.geometry, tracer = inputs.tracer, host = inputs.host
        let version = Attribute<Int>(inputs.subgraph, value: 0, isEqual: { $0 == $1 })
        let height = Attribute<CGFloat>(inputs.subgraph, isEqual: { $0 == $1 }) {
            _ = version.value
            return bar.layout(width: whole.value.size.width)
        }
        var count = 0
        bar.heightChanged = { [weak version] in
            count += 1
            version?.setValue(count)
        }

        let containerInputs = inputs
        let requesting = containerInputs.requesting(NavigationTitleKey.self).requesting(NavigationSubtitleKey.self).requesting(ToolbarItemsKey.self)
            .requesting(NavigationChromeKey.self).requesting(WindowConfigurationKey.self)
        // The height follows the width, so it may not be part of the size the container reports.
        var outputs = requesting.makeUnaryLayout(component: "navigationBar", separatePlacement: false, body: { inner in
            var inner = inner
            let geometry = inner.geometry
            inner.providesNavigationBar = false
            inner.safeArea = Attribute<SafeArea>(inner.subgraph, isEqual: { $0 == $1 }) {
                safeArea.value.inside(whole.value.frame, content: geometry.value.frame)
            }
            return body(inner)
        }) { child, path in
            NavigationBarSpaceComputer(height: height, child: child, path: path, tracer: tracer)
        }

        var barInputs = inputs
        barInputs.accessibility = nil
        barInputs.geometry = Attribute<ViewGeometry>(inputs.subgraph, isEqual: { $0 == $1 }) {
            let frame = whole.value.frame, size = CGSize(width: frame.width, height: height.value)
            return ViewGeometry(origin: frame.origin, size: size, proposal: ProposedViewSize(size))
        }
        barInputs.makePlatformNode(content: inputs.constant(.platformView(PlatformViewToken(object: bar.view, version: 0))))

        let subgraph = inputs.subgraph
        let title = outputs.preferences.attribute(for: NavigationTitleKey.self, in: subgraph)
        let subtitle = outputs.preferences.attribute(for: NavigationSubtitleKey.self, in: subgraph)
        let items = outputs.preferences.attribute(for: ToolbarItemsKey.self, in: subgraph)
        let chrome = outputs.preferences.attribute(for: NavigationChromeKey.self, in: subgraph)
        let window = outputs.preferences.attribute(for: WindowConfigurationKey.self, in: subgraph)
        let contents = Attribute<NavigationBarContents>(subgraph, isEqual: { $0 == $1 }) {
            var contents = NavigationBarContents()
            contents.toolbar = WindowToolbar(items: items?.value ?? [], chrome: chrome?.value ?? NavigationChrome())
            contents.title = title?.value?.plainString
            contents.subtitle = subtitle?.value
            contents.isHidden = window?.value.isToolbarHidden == true
            contents.isBackgroundHidden = window?.value.isToolbarBackgroundHidden == true
            return contents
        }
        contents.onChange = { value in host.enqueueAfterUpdate { bar.show(value) } }
        contents.isEager = true

        // The rest is the window's.
        outputs.preferences[NavigationTitleKey.self] = inputs.constant(nil)
        outputs.preferences[NavigationSubtitleKey.self] = inputs.constant(nil)
        outputs.preferences[ToolbarItemsKey.self] = inputs.constant([])
        outputs.preferences[NavigationChromeKey.self] = inputs.constant(NavigationChrome())
        outputs.preferences[WindowConfigurationKey.self] = Attribute<WindowConfiguration>(subgraph, isEqual: { $0 == $1 }) {
            var value = window?.value ?? WindowConfiguration()
            (value.isToolbarHidden, value.isToolbarBackgroundHidden) = (nil, nil)
            return value
        }
        return outputs
    }
}

/// The content below the bar.
private final class NavigationBarSpaceComputer: UnaryLayoutComputer {
    private let height: Attribute<CGFloat>

    init(height: Attribute<CGFloat>, child: LayoutComputer, path: ViewPath, tracer: UpdateTracer) {
        self.height = height
        super.init(child: child, path: path, tracer: tracer)
    }

    override func computeSize(_ proposal: ProposedViewSize) -> CGSize {
        child.sizeThatFits(proposal)
    }

    override func placeChild(in geometry: ViewGeometry, child: LayoutComputer) -> ViewGeometry {
        let bar = min(height.value, geometry.size.height)
        let size = CGSize(width: geometry.size.width, height: geometry.size.height - bar)
        let proposal = ProposedViewSize(size), fits = child.sizeThatFits(proposal)
        return ViewGeometry(
            origin: CGPoint(x: geometry.origin.x + (size.width - fits.width) / 2, y: geometry.origin.y + bar + (size.height - fits.height) / 2),
            size: fits, proposal: proposal)
    }
}

extension SafeArea {
    /// The area of what is left at `frame` of a view at `whole`.
    func inside(_ whole: CGRect, content frame: CGRect) -> SafeArea {
        let taken = EdgeInsets(
            top: max(0, frame.minY - whole.minY), leading: max(0, frame.minX - whole.minX),
            bottom: max(0, whole.maxY - frame.maxY), trailing: max(0, whole.maxX - frame.maxX))
        // The keyboard stays the keyboard's, for the views that ignore it.
        let keyboard = touching(whole, EdgeInsets(top: 0, leading: 0, bottom: insets.keyboard, trailing: 0)).bottom
        return SafeArea(rect: frame, insets: SafeAreaInsets(
            container: touching(whole, insets.container).adding(taken), keyboard: keyboard > 0 ? keyboard + taken.bottom : 0))
    }
}
