import Foundation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

struct LazyRow: View {
    let index: Int
    var body: some View {
        let _ = Counter.hit("LazyRow")
        Text("row \(index)").frame(height: 20)
    }
}

@MainActor
@Suite(.serialized)
struct LazyTests {
    init() { Counter.reset() }

    @Test func lazyVStackBuildsOnlyVisibleRows() {
        let host = TestHost(ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(0..<1000, id: \.self) { LazyRow(index: $0) }
            }
        }, size: CGSize(width: 300, height: 200))
        // 200pt viewport of 20pt rows (+ overscan) → a few dozen rows, not 1000.
        #expect(Counter["LazyRow"] > 5)
        #expect(Counter["LazyRow"] < 40)
        #expect(host.texts.contains("row 0"))
        #expect(!host.texts.contains("row 500"))

        Counter.reset()
        host.scroll(to: CGPoint(x: 0, y: 10_000))
        #expect(host.texts.contains("row 500"))
        #expect(!host.texts.contains("row 0"))
        #expect(Counter["LazyRow"] < 40)
        // Rows are placed at their real offsets in the scroll content.
        let row = host.view(withText: "row 500")!
        #expect(row.absoluteFrame.midY == 10_010)
    }

    /// A text in a frame still lines up by its own baseline (a list's markers beside its items).
    @Test func framesKeepTheirContentsAlignmentGuides() {
        let host = TestHost(HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("a").frame(width: 40, height: 60)
            Text("b").frame(minWidth: 40, alignment: .trailing)
            Text("c")
        }, size: CGSize(width: 300, height: 200))
        let tops = ["a", "b", "c"].map { host.view(withText: $0)!.absoluteFrame.minY }
        #expect(abs(tops[0] - tops[2]) < 0.01 && abs(tops[1] - tops[2]) < 0.01, "\(tops)")
    }

    /// Frames and padding place their content with what sizing offered it: a bar beside text in a scrolled column stays as
    /// high as the text (Markdown's quotes, next to pictures).
    @Test func flexibleViewsInAScrolledColumnKeepTheirIdealHeight() {
        let host = TestHost(ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    Color.red.frame(width: 3)
                    Text("quote").frame(height: 40)
                }
                Color.blue.aspectRatio(2, contentMode: .fit)
                Text("after").frame(height: 20)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }, size: CGSize(width: 320, height: 200))
        let after = host.view(withText: "after")!.absoluteFrame
        #expect(abs(after.midY - 210) < 0.01, "\(after)")
    }

    @Test func eagerVStackBuildsEverything() {
        _ = TestHost(ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<200, id: \.self) { LazyRow(index: $0) }
            }
        }, size: CGSize(width: 300, height: 200))
        #expect(Counter["LazyRow"] == 200)
    }

    /// A lazy stack that comes in where the content is scrolled to shows its rows at once (Database's sidebar: a
    /// connection's tables, under other rows).
    @Test func lazyStackAppearingInTheMiddleOfTheViewportShowsItsRows() {
        struct Screen: View {
            @State private var opens = false
            var body: some View {
                ScrollView {
                    VStack(spacing: 0) {
                        Color.red.frame(height: 400)
                        Button("Open") { opens = true }.frame(height: 20)
                        if opens { LazyVStack(spacing: 0) { ForEach(0..<5, id: \.self) { LazyRow(index: $0) } } }
                        Color.red.frame(height: 400)
                    }
                }
            }
        }
        let host = TestHost(Screen(), size: CGSize(width: 300, height: 200))
        host.scroll(to: CGPoint(x: 0, y: 380))
        host.tap("Open")
        #expect(host.texts.contains("row 0"))
        #expect(host.texts.contains("row 4"))
    }

    @Test func listIsLazy() {
        _ = TestHost(List {
            ForEach(0..<1000, id: \.self) { LazyRow(index: $0) }
        }, size: CGSize(width: 300, height: 200))
        #expect(Counter["LazyRow"] < 60)
    }

    @Test func scrollViewReaderScrollsToRow() {
        struct Screen: View {
            var body: some View {
                ScrollViewReader { proxy in
                    VStack {
                        Button("Jump") { proxy.scrollTo(700, anchor: .top) }
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(0..<1000, id: \.self) { LazyRow(index: $0) }
                            }
                        }
                    }
                }
            }
        }
        let host = TestHost(Screen(), size: CGSize(width: 300, height: 300))
        #expect(!host.texts.contains("row 700"))
        host.tap("Jump")
        host.flush()
        #expect(host.texts.contains("row 700"))
        let scroll = host.allViews.first { if case .scrollView = $0.content { return true }; return false }!
        guard case .scrollView(let resolved) = scroll.content else { return }
        #expect(resolved.requestedOffset?.y == 14_000)
    }
}
