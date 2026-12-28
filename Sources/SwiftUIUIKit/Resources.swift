#if os(iOS)
import DeveloperToolsSupport
import UIKit
import _SwiftUICore

// Xcode's generated symbols for an app's asset catalog.

@available(iOS 17.0, *)
extension Color {
    public init(_ resource: ColorResource) { self.init(uiColor: UIColor(resource: resource)) }
}

@available(iOS 17.0, *)
extension Image {
    public init(_ resource: ImageResource) { self.init(uiImage: UIImage(resource: resource)) }
}
#endif
