import Foundation
import Observation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

@Observable
final class ScrollLog {
    var events: [String] = []
}

@MainActor
@Suite(.serialized)
struct ScrollFeatureTests {
    private func scrollNode(_ host: TestHost) -> HeadlessView {
        host.allViews.first { if case .scrollView = $0.content { true } else { false } }!
    }

    @Test func contentMarginsInsetScrollContent() {
        let host = TestHost(
            ScrollView { Color.red.frame(height: 50) }.contentMargins(10).frame(width: 200, height: 100),
            size: CGSize(width: 200, height: 100)
        )
        let fill = host.allViews.first { if case .color = $0.content { true } else { false } }!
        #expect(fill.frame == CGRect(x: 10, y: 10, width: 180, height: 50))
        guard case .scrollView(let model) = scrollNode(host).content else { Issue.record("no scroll view"); return }
        #expect(model.contentSize.height + model.contentOrigin.y == 70)
    }

    /// The position names a pane, never an identified view in it: those are not the target layout's own.
    @Test func scrollPositionNamesTheTargetLayoutsChildren() {
        final class Box { var id: String?; var written: [String?] = [] }
        struct Pages: View {
            let box: Box
            var body: some View {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(["first", "second"], id: \.self) { page in
                            VStack(spacing: 0) { ForEach(["a-\(page)", "b-\(page)"], id: \.self) { Text($0) } }.frame(width: 100)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollPosition(id: Binding(get: { box.id }, set: { box.id = $0; box.written.append($0) }))
            }
        }
        let box = Box()
        let host = TestHost(Pages(box: box), size: CGSize(width: 100, height: 100))
        host.scroll(to: CGPoint(x: 100, y: 0))
        #expect(box.id == "second")
        #expect(box.written.allSatisfy { $0 == "first" || $0 == "second" })
    }

    @Test func scrollConfigurationReachesScrollView() {
        let host = TestHost(
            ScrollView { Text("x") }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.bottom)
                .scrollClipDisabled(),
            size: CGSize(width: 100, height: 100)
        )
        guard case .scrollView(let model) = scrollNode(host).content else { Issue.record("no scroll view"); return }
        #expect(model.verticalIndicator == .hidden && model.horizontalIndicator == .hidden)
        #expect(model.verticalBounce == .basedOnSize)
        #expect(model.initialAnchor == .bottom)
        #expect(!model.clipsContent)
    }

    @Test func scrollTransitionFollowsViewport() {
        let host = TestHost(
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<4) { index in
                        Color.blue.frame(height: 100)
                            .scrollTransition { effect, phase in effect.opacity(phase.isIdentity ? 1 : 0) }
                    }
                }
            }
            .frame(width: 100, height: 200),
            size: CGSize(width: 100, height: 200)
        )
        func opacities() -> [Double] {
            host.allViews.compactMap { if case .effect(.opacity(let value)) = $0.content { value } else { nil } }
        }
        #expect(opacities() == [1, 1, 0, 0])
        host.scroll(to: CGPoint(x: 0, y: 50))
        // Rows half out of the viewport are half way through their transition.
        #expect(opacities() == [0.5, 1, 0.5, 0])
    }

    @Test func scrollVisibilityAndTargetsAreReported() {
        let log = ScrollLog()
        let host = TestHost(
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<4, id: \.self) { index in
                        Color.blue.frame(height: 100)
                            .onScrollVisibilityChange { visible in log.events.append("\(index) \(visible)") }
                    }
                }
            }
            .onScrollTargetVisibilityChange(idType: Int.self) { ids in log.events.append("targets \(ids)") }
            .frame(width: 100, height: 200),
            size: CGSize(width: 100, height: 200)
        )
        host.scroll(to: CGPoint(x: 0, y: 1))  // reports geometry after the first layout
        #expect(log.events.contains("0 true") && log.events.contains("1 true") && !log.events.contains("2 true"))
        #expect(log.events.contains("targets [0, 1]"))
        log.events.removeAll()
        host.scroll(to: CGPoint(x: 0, y: 200))
        #expect(log.events.contains("0 false") && log.events.contains("2 true") && log.events.contains("3 true"))
        #expect(log.events.contains("targets [2, 3]"))
    }

    @Test func pagingSnapsToPagesAndPhasesAreReported() {
        let log = ScrollLog()
        let host = TestHost(
            ScrollView { Color.red.frame(height: 1000) }
                .scrollTargetBehavior(.paging)
                .onScrollPhaseChange { old, new in log.events.append("\(old)->\(new)") }
                .frame(width: 100, height: 200),
            size: CGSize(width: 100, height: 200)
        )
        let actions = scrollNode(host).node!.actions
        #expect(actions.scrollSnapTarget?(CGPoint(x: 0, y: 290)) == CGPoint(x: 0, y: 200))
        #expect(actions.scrollSnapTarget?(CGPoint(x: 0, y: 310)) == CGPoint(x: 0, y: 400))
        #expect(actions.scrollSnapTarget?(CGPoint(x: 0, y: 950)) == CGPoint(x: 0, y: 800))
        actions.scrollPhase?(.interacting)
        actions.scrollPhase?(.idle)
        #expect(log.events == ["idle->interacting", "interacting->idle"])
    }

    @Test func visualEffectUsesGeometry() {
        let host = TestHost(
            Color.red.frame(width: 50, height: 40).visualEffect { effect, proxy in effect.offset(y: proxy.size.height) },
            size: CGSize(width: 100, height: 100)
        )
        let transforms = host.allViews.compactMap { view -> CGSize? in
            if case .effect(.transform(let offset, _, _, _)) = view.content { return offset } else { return nil }
        }
        #expect(transforms == [CGSize(width: 0, height: 40)])
    }

    /// `GeometryProxy.bounds(of: .scrollView)`: the visible region in the view's own coordinates
    /// (what ComponentKit's lazy stack plans from); nil outside a scroll view.
    @Test func boundsOfScrollViewIsTheVisibleRegionInLocalCoordinates() {
        final class Box { var bounds: CGRect?? = .none; var outside: CGRect?? = .none }
        let box = Box()
        let host = TestHost(VStack(spacing: 0) {
            Color.blue.frame(height: 20)
                .onGeometryChange(for: CGRect?.self) { $0.bounds(of: .scrollView) } action: { box.outside = .some($0) }
            ScrollView {
                VStack(spacing: 0) {
                    Color.red.frame(height: 100)
                    Color.green.frame(height: 1000)
                        .onGeometryChange(for: CGRect?.self) { $0.bounds(of: .scrollView) } action: { box.bounds = .some($0) }
                }
            }
        }, size: CGSize(width: 200, height: 320))
        #expect(box.outside == .some(nil))
        #expect(box.bounds == .some(CGRect(x: 0, y: -100, width: 200, height: 300)))
        host.scroll(to: CGPoint(x: 0, y: 250), scrollViewAt: 0)
        #expect(box.bounds == .some(CGRect(x: 0, y: 150, width: 200, height: 300)))
    }

    /// The scroll view owns its offset: content that changes size above or below the visible part
    /// while (or after) the user scrolls never moves it back, and an explicit `scrollTo` applies once.
    /// (Apple's SwiftUI re-applied a stale offset when a lazy stack's content changed mid-scroll,
    /// and the page bounced back.)
    @Test func contentChangesNeverMoveTheOffsetBack() {
        struct Screen: View {
            let model: ScrollHeights
            let lazy: Bool
            var body: some View {
                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        Button("Jump") { proxy.scrollTo(50, anchor: .top) }
                        ScrollView {
                            if lazy {
                                LazyVStack(spacing: 0) { rows }
                            } else {
                                VStack(spacing: 0) { rows }
                            }
                        }
                    }
                }
            }
            var rows: some View {
                ForEach(0..<100, id: \.self) { index in
                    Text("row \(index)").frame(height: model.heights[index] ?? 40)
                }
            }
        }
        for lazy in [false, true] {
            let model = ScrollHeights()
            let host = TestHost(Screen(model: model, lazy: lazy), size: CGSize(width: 300, height: 400))
            let scroll = scrollNode(host)
            host.tap("Jump")
            #expect(scroll.contentOffset.y == 2000)
            // The user scrolls on; rows above and below change size, a few times.
            host.scroll(by: CGPoint(x: 0, y: 30), frames: 10)
            #expect(scroll.contentOffset.y == 2300)
            model.heights[10] = 140
            host.flush()
            model.heights[90] = 10
            host.flush()
            host.scroll(by: CGPoint(x: 0, y: 5), frames: 2)
            model.heights[11] = 90
            host.flush()
            #expect(scroll.contentOffset.y == 2310)
        }
    }
}

@Observable
final class ScrollHeights {
    var heights: [Int: CGFloat] = [:]
}
