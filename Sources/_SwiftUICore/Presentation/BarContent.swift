#if os(iOS)
import Foundation
import CoreGraphics

// A bar's items are SwiftUI views, each with a graph of its own (a bar lays them out, not the page). What is only a
// button or a menu with a symbol or a few words becomes the bar's native item, made from what the view renders; anything
// else shows as the view it is.

/// Where the presentations of a graph for a part of a window show: over the window.
@MainActor
public final class GraphPresenter {
    public private(set) weak var graph: ViewGraph?
    /// The part's origin in the window's root now
    public let place: () -> CGPoint
    /// The bar item that stands for the part
    public weak var item: AnyObject?
    /// Takes back what a bar sets for its items: a sheet's content isn't in the bar.
    let restore: (inout EnvironmentValues) -> Void

    public init(graph: ViewGraph, environment: EnvironmentValues, place: @escaping () -> CGPoint) {
        self.graph = graph
        self.place = place
        restore = { target in
            target.labelStyleBox = environment.labelStyleBox
            target.font = environment.font
            target.imageScale = environment.imageScale
            target._isInBar = false
            target.toggleStyle = environment.toggleStyle
            target.menuIndicatorVisibility = environment.menuIndicatorVisibility
            if environment._barTintIsDefault { target.tint = nil }
        }
    }
}

/// `ResolvedPopover`'s bar item: the same one, or not.
public struct PopoverItem: Equatable, @unchecked Sendable {
    public private(set) weak var object: AnyObject?
    init(_ object: AnyObject?) { self.object = object }
    public static func == (a: PopoverItem, b: PopoverItem) -> Bool { a.object === b.object }
}

private struct BarTintKey: EnvironmentKey { static let defaultValue = false }
private struct IsInBarKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// The bar tints the item, not the app.
    public var _barTintIsDefault: Bool {
        get { self[BarTintKey.self] }
        set { self[BarTintKey.self] = newValue }
    }

    /// A bar's item: it draws what is on.
    var _isInBar: Bool {
        get { self[IsInBarKey.self] }
        set { self[IsInBarKey.self] = newValue }
    }

    /// What views in a bar look like: symbols a little larger, labels only their icon, toggles as buttons.
    public mutating func _applyBarStyle() {
        if font == nil { font = .body.weight(.medium) }
        imageScale = .large
        _isInBar = true
        if labelStyleBox == nil {
            let style = IconOnlyLabelStyle()
            labelStyleBox = AnyLabelStyleBox(make: { AnyView(style.makeBody(configuration: $0)) }, identity: ObjectIdentifier(IconOnlyLabelStyle.self), style: style)
        }
        if toggleStyle == .automatic || toggleStyle == .switch { toggleStyle = .button }
        menuIndicatorVisibility = .hidden
    }
}

/// A button or a menu in a bar, as its view renders.
public struct BarContent {
    public var title: String?
    public var image: ResolvedImage?
    /// The words' or the symbol's color
    public var color: Color.Resolved?
    public var button: ResolvedButton?
    public var isEnabled = true
    /// Pressed in place of the item
    public weak var buttonNode: RenderNode?
    /// Has the menu
    public weak var menuNode: RenderNode?
    public var label: String?

    public func looksLike(_ other: BarContent) -> Bool {
        title == other.title && image == other.image && color == other.color && button == other.button && isEnabled == other.isEnabled
            && buttonNode === other.buttonNode && menuNode === other.menuNode && label == other.label
    }
}

extension ViewGraph {
    var presentationHostDialogs: (any NativeDialogHost)? { AnyAttribute.withoutDependencies { rootEnvironment._nativeDialogs } }

    /// The root view as a bar's native item, if it is no more than that.
    public var barContent: BarContent? {
        var content = BarContent(), isPlain = true
        func look(_ node: RenderNode, inButton: Bool) {
            guard isPlain else { return }
            var inButton = inButton
            if let label = node.accessibility?.label, content.label == nil { content.label = label }
            switch node.content {
            case .empty: break
            case .text(let text):
                guard inButton, content.title == nil, !text.string.isEmpty, text.runs.isEmpty else { return isPlain = false }
                content.title = text.string
                content.color = text.color
            case .image(let image):
                guard inButton, content.image == nil, !image.isResizable, case .system = image.source else { return isPlain = false }
                content.image = image
                content.color = image.tint
            case .button(let button):
                guard content.button == nil else { return isPlain = false }
                content.button = button
                content.buttonNode = node
                content.isEnabled = button.isEnabled
                inButton = true
            case .effect(let effect):
                switch effect {
                case .menu(let opensOnTap, let isEnabled):
                    guard opensOnTap, content.menuNode == nil else { return isPlain = false }
                    content.menuNode = node
                    if !isEnabled { content.isEnabled = false }
                case .opacity(let opacity):
                    // Nothing there is seen: a menu's content while it's open
                    if opacity == 0 { return }
                case .group, .tapTarget, .popover: break
                default: return isPlain = false
                }
            default: return isPlain = false
            }
            for child in node.children { look(child, inButton: inButton) }
        }
        look(renderer.root, inButton: false)
        guard isPlain, content.button != nil, (content.title == nil) != (content.image == nil) else { return nil }
        return content
    }
}
#endif
