#if os(Android)
import Foundation
import _SwiftUICore

/// Hosts a view of the Android side (Kotlin's `NativeViews`) at the size it is given.
struct AndroidNativeView: View {
    let view: AndroidPlatformView

    var body: Never { fatalError("AndroidNativeView has no body") }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _makePlatformViewHost(view: view, inputs: inputs, make: { _, _, _ in Provider() }, update: { provider, value, _, _ in
            (provider as! Provider).view = value.view
        })
    }

    static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs {
        _ViewListOutputs.unaryElement(view: view, inputs: inputs)
    }

    private final class Provider: _PlatformViewProvider {
        var view: AndroidPlatformView?
        var platformView: AnyObject { view ?? AndroidPlatformView(id: -1) }
        func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { proposal.replacingUnspecifiedDimensions() }
        func dismantle() { view = nil }
    }
}
#endif
