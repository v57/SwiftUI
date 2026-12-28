#if os(iOS)
import Foundation

// Modifiers only iOS has. Those without a counterpart in this SwiftUI's own views (its lists draw no chevrons) take
// their value and change nothing.

extension View {
    public func navigationLinkIndicatorVisibility(_ visibility: Visibility) -> some View { self }
}
#endif
