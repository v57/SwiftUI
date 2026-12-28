import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Gives a backend's own modifiers the platform view around a view (`UIGestureRecognizerRepresentable`).
public struct _PlatformAttachmentModifier: PlatformEffectModifier {
    static var hasActions: Bool { true }
    static var pathComponent: String { "attachment" }
    let attached: @MainActor (AnyObject) -> Void

    func effect(size: CGSize) -> DisplayEffect { .group }

    func actions(modifier: Attribute<Self>) -> RenderActions {
        var actions = RenderActions()
        actions.attached = { [weak modifier] view in
            guard let modifier else { return }
            AnyAttribute.withoutDependencies { modifier.value.attached(view) }
        }
        return actions
    }
}

extension View {
    /// Not Apple API: `attached` gets the platform view that holds this view, once.
    public func _platformAttachment(_ attached: @escaping @MainActor (AnyObject) -> Void) -> some View {
        modifier(_PlatformAttachmentModifier(attached: attached))
    }
}
