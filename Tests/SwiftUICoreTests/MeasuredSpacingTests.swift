import Foundation
import SwiftUIHeadless
import Testing
@testable import _SwiftUICore

/// Distances recorded from Apple's SwiftUI on iOS and macOS.
@MainActor
@Suite struct MeasuredSpacingTests {
    private let text = ViewSpacing.text(TextSpacing(above: 5, below: 9, leading: 2))

    @Test func aFrameWithAHeightHasTheUsualSpacing() {
        #expect(text.distance(to: text, along: .vertical) == 2)
        #expect(text.inFrame.distance(to: text.inFrame, along: .vertical) == 8)
        #expect(text.distance(to: text.inFrame, along: .vertical) == 9)
        #expect(text.inFrame.distance(to: text, along: .vertical) == 5)
        #expect(ViewSpacing.spacer.inFrame.distance(to: text, along: .vertical) == 0)
    }

    @Test func framesAndEmptyStacks() {
        func height<V: View>(_ view: V) -> CGFloat {
            var height: CGFloat = 0
            let host = TestHost(VStack { Color.red.frame(height: 10); view }.fixedSize().onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 })
            host.flush()
            return height
        }
        #expect(height(Color.blue.frame(height: 10)) == 28)
        #expect(height(VStack { }) == 10)
        #expect(height(ZStack { }) == 10)
        #expect(height(Spacer().frame(height: 10)) == 20)
    }

    @Test func aScrollViewsContainerIsWithoutItsInsets() {
        let bars = EdgeInsets(top: 60, leading: 0, bottom: 30, trailing: 0), margins = EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0)
        let geometry = ScrollGeometry(
            scrolled: .zero, contentSize: CGSize(width: 50, height: 900), viewSize: CGSize(width: 50, height: 400), margins: margins, bars: bars, isList: false)
        #expect(geometry.containerSize.height == 290 && geometry.contentOffset.y == -70 && geometry.contentInsets.bottom == 40)
        #expect(geometry.visibleRect.height == 400 && geometry.bounds.height == 290 && geometry.scrolled == .zero)
        let list = ScrollGeometry(
            scrolled: .zero, contentSize: CGSize(width: 50, height: 900), viewSize: CGSize(width: 50, height: 400), margins: margins, bars: bars, isList: true)
        #expect(list.containerSize.height == 400)
    }
}

/// A label's icon stands at the first line of its title, as in SwiftUI, not at the middle of all of it.
@Test @MainActor func labelIconAtFirstLine() {
    var frames: [String: CGRect] = [:]
    let host = TestHost(
        Label {
            VStack(alignment: .leading, spacing: 0) { Text("One"); Text("Two"); Text("Three") }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames["title"] = $0 }
        } icon: {
            Color.red.frame(width: 10, height: 10)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames["icon"] = $0 }
        }
    )
    host.flush()
    let title = frames["title"]!, icon = frames["icon"]!
    #expect(icon.midY < title.minY + title.height / 3)
    #expect(icon.midY > title.minY)
}
