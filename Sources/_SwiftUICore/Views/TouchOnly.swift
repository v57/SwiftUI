#if os(iOS)
import Foundation

// Modifiers only iOS has. Those without a counterpart in this SwiftUI's own views (its lists draw no chevrons) take
// their value and change nothing.

extension View {
    public func navigationLinkIndicatorVisibility(_ visibility: Visibility) -> some View { self }

    /// Pages push whatever the transition: a zoom from its source isn't drawn.
    public func navigationTransition(_ style: some NavigationTransition) -> some View { self }
}

public protocol NavigationTransition {}

public struct AutomaticNavigationTransition: NavigationTransition {}

public struct ZoomNavigationTransition: NavigationTransition {
    let sourceID: AnyHashable
    let namespace: Namespace.ID
}

extension NavigationTransition where Self == AutomaticNavigationTransition {
    public static var automatic: AutomaticNavigationTransition { AutomaticNavigationTransition() }
}

extension NavigationTransition where Self == ZoomNavigationTransition {
    public static func zoom(sourceID: some Hashable, in namespace: Namespace.ID) -> ZoomNavigationTransition {
        ZoomNavigationTransition(sourceID: AnyHashable(sourceID), namespace: namespace)
    }
}
#endif
