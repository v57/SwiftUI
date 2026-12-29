import Foundation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

private struct Tagging: ViewModifier {
    func body(content: Content) -> some View {
        let _ = Counter.hit("Tagging")
        content.tag(5)
    }
}

private struct InRow: ViewModifier {
    func body(content: Content) -> some View {
        HStack {
            content
            Text("+")
        }
    }
}

private struct Twice: ViewModifier {
    func body(content: Content) -> some View {
        content
        content
    }
}

/// Lists what a container sees of its content.
private struct Listing<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack {
            Group(subviews: content) { subviews in
                Text(subviews.map { $0.containerValues.tag(for: Int.self).map(String.init) ?? "-" }.joined(separator: " "))
                ForEach(subviews) { $0 }
            }
        }
    }
}

/// A custom modifier on several views, as recorded from Apple's SwiftUI (iOS 26).
@MainActor
@Suite(.serialized)
struct ModifierListTests {
    init() { Counter.reset() }

    @Test func bodyRunsOnceForAllViewsAndPassesTheirTraitsOn() {
        let host = TestHost(Listing {
            Group { Text("a"); Text("b") }.modifier(Tagging())
        })
        #expect(host.texts == ["5 5", "a", "b"])
        #expect(Counter["Tagging"] == 1)
    }

    @Test func contentInAStackIsAllViewsInOneStack() {
        let host = TestHost(Listing {
            Group { Text("a"); Text("b") }.modifier(InRow())
        })
        #expect(host.texts == ["-", "a", "b", "+"])
        let a = host.view(withText: "a")!.absoluteFrame, b = host.view(withText: "b")!.absoluteFrame
        #expect(a.midY == b.midY && a.maxX < b.minX)
    }

    @Test func contentTwiceIsEachViewTwice() {
        let host = TestHost(Listing {
            Group { Text("a"); Text("b") }.modifier(Twice())
        })
        #expect(host.texts == ["- - - -", "a", "b", "a", "b"])
    }

    @Test func containerValuesHaveTheTag() {
        let host = TestHost(Listing {
            Text("a").tag(1)
            Text("b").tag("word")
            ForEach(7..<9) { Text("\($0)") }
        })
        #expect(host.texts == ["1 - 7 8", "a", "b", "7", "8"])
    }

    /// Among equally flexible views the one with the largest minimum gets its size first.
    @Test func largestMinimumFirst() {
        let host = TestHost(HStack(spacing: 0) {
            Text("a").frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Text("b").frame(minWidth: 60, maxWidth: .infinity, alignment: .leading)
        }.frame(width: 100))
        let a = host.view(withText: "a")!.absoluteFrame, b = host.view(withText: "b")!.absoluteFrame
        #expect(b.minX - a.minX == 40)
    }

    /// A row knows its place in the whole list, not among the rows near the viewport.
    @Test func lazyPositionCountsTheWholeList() {
        let host = TestHost(ScrollView {
            LazyVStack(spacing: 0) { ForEach(0..<100) { Position(id: $0).frame(height: 40) } }
        }, size: CGSize(width: 200, height: 200))
        #expect(host.texts.contains("0 of 100"))
        #expect(host.texts.contains("4 of 100"))
        #expect(!host.texts.contains("50 of 100"))
    }
}

/// Shows where its container says it is.
private struct Position: View {
    let id: Int
    var body: Never { fatalError() }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let position = inputs.listItem?.position(in: inputs.subgraph)
        let text = Attribute<Text>(inputs.subgraph) { Text("\(position?.value.index ?? -1) of \(position?.value.count ?? -1)") }
        return Text._makeView(view: _GraphValue(text), inputs: inputs)
    }
}
