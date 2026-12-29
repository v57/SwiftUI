import Foundation
import Observation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

@Observable
@MainActor
private final class CountModel { var value = 1 }

/// API for code written for earlier systems, and what popular libraries use.
@MainActor
struct CompatibilityTests {
    @Test func theFirstOfAKindOfTextModifierCounts() {
        let environment = EnvironmentValues()
        func resolve(_ text: Text) -> ResolvedText { text.resolve(in: environment) }
        #expect(resolve(Text("a").bold().fontWeight(.light)) == resolve(Text("a").bold()))
        #expect(resolve(Text("a").bold(false).bold()) == resolve(Text("a")))
        #expect(resolve(Text("a").foregroundColor(.red).foregroundStyle(.blue)) == resolve(Text("a").foregroundColor(.red)))
        #expect(resolve(Text("a").foregroundColor(nil).foregroundColor(.red)) == resolve(Text("a")))
        #expect(resolve(Text("a").font(.title).font(.caption)) == resolve(Text("a").font(.title)))
        #expect(resolve(Text("a").underline(false).underline()) == resolve(Text("a")))
        #expect(resolve(Text("a").kerning(5).kerning(0)) == resolve(Text("a").kerning(5)))
        #expect(resolve(Text("a").fontDesign(.serif).fontDesign(.monospaced)) == resolve(Text("a").fontDesign(.monospaced)))
    }

    @Test func strokedPathCoversTheLine() {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 100, y: 0))
        for outline in [path.strokedPath(StrokeStyle(lineWidth: 10)), path._outline(StrokeStyle(lineWidth: 10))] {
            #expect(outline.boundingRect == CGRect(x: 0, y: -5, width: 100, height: 10))
        }
        #expect(path._outline(StrokeStyle(lineWidth: 10, lineCap: .square)).boundingRect == CGRect(x: -5, y: -5, width: 110, height: 10))
        let dashes = path._outline(StrokeStyle(lineWidth: 2, dash: [10, 15]))
        #expect(dashes.elements.filter { $0 == .closeSubpath }.count == 4)
    }

    @Test func portableStrokeAgreesWithCoreGraphics() {
        #if canImport(CoreGraphics) && canImport(ObjectiveC)
        var path = Path()
        path.addLines([CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 20), CGPoint(x: 30, y: 70), CGPoint(x: 80, y: 75)])
        for style in [StrokeStyle(lineWidth: 8), StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round), StrokeStyle(lineWidth: 8, lineCap: .square, lineJoin: .bevel), StrokeStyle(lineWidth: 5, dash: [7, 3, 2])] {
            let ours = path._outline(style).cgPath, theirs = path.strokedPath(style).cgPath
            var differing = 0
            for x in 0 ..< 100 { for y in 0 ..< 100 {
                let point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                if ours.contains(point) != theirs.contains(point) { differing += 1 }
            } }
            #expect(differing <= 6, "\(style)")
        }
        #endif
    }

    private struct Toggling: Gesture {
        let report: @MainActor (Bool) -> Void
        @State private var isOn = false
        var body: some Gesture<Void> {
            TapGesture().onEnded {
                isOn.toggle()
                report(isOn)
            }
        }
    }

    @Test func aGestureOfTheAppsOwnKeepsItsState() {
        var reported: [Bool] = []
        let host = TestHost(Text("Here").gesture(Toggling { reported.append($0) }), size: CGSize(width: 100, height: 100))
        for _ in 0 ..< 3 { host.tap("Here") }
        #expect(reported == [true, false, true])
    }

    @Test func onChangeWithOneParameterGivesTheNewValue() {
        let model = CountModel()
        var seen: [Int] = []
        let host = TestHost(Observing(value: { model.value }) { seen.append($0) }, size: CGSize(width: 100, height: 100))
        model.value = 5
        host.flush()
        #expect(seen == [5])
    }

    private struct Observing: View {
        let value: @MainActor () -> Int
        let action: @MainActor (Int) -> Void
        var body: some View { Color.red.onChange(of: value(), perform: { new in action(new) }) }
    }

    @Test func presentationModeDismisses() {
        var dismissed = 0
        var environment = EnvironmentValues()
        environment[DismissKey.self] = DismissAction { dismissed += 1 }
        environment.presentationMode.wrappedValue.dismiss()
        #expect(dismissed == 0) // Nothing is presented.
        environment.isPresented = true
        environment.presentationMode.wrappedValue.dismiss()
        #expect(dismissed == 1)
    }

    @Test func textSizesConvert() {
        for (size, category) in zip(DynamicTypeSize.allCases, ContentSizeCategory.allCases) {
            #expect(ContentSizeCategory(size) == category)
            #expect(DynamicTypeSize(category) == size)
        }
        #expect(ContentSizeCategory.accessibilityLarge.isAccessibilityCategory && !ContentSizeCategory.large.isAccessibilityCategory)
    }

    @Test func withAnimationIsCallableFromAnywhere() {
        nonisolated func anywhere() -> Int { withAnimation(.default) { 3 } }
        #expect(anywhere() == 3)
        #expect(Transaction.current.animation == nil)
    }

    @Test func aFieldReportsReturn() {
        var commits = 0
        let host = TestHost(TextField("Name", text: .constant(""), onCommit: { commits += 1 }), size: CGSize(width: 200, height: 40))
        host.allViews.compactMap { $0.node?.actions.submit }.first?()
        #expect(commits == 1)
    }
}
