import SwiftUIHeadless
import Testing
@testable import _SwiftUICore

private struct Written: EnvironmentKey { static let defaultValue = "-" }
private struct State1: EnvironmentKey { static let defaultValue = "-" }
extension EnvironmentValues {
    fileprivate var written: String {
        get { self[Written.self] }
        set { self[Written.self] = newValue }
    }
    fileprivate var state1: String {
        get { self[State1.self] }
        set { self[State1.self] = newValue }
    }
}

private struct Reader: View {
    let name: String
    @Environment(\.written) private var written
    @Environment(\.state1) private var state
    var body: some View { Text("\(name) \(written) \(state)") }
}

private struct Boxed: View {
    let name: String
    var body: some View { VStack { Reader(name: name) } }
}

private struct Placing: ViewModifier {
    func body(content: Content) -> some View { content.environment(\.written, "modifier") }
}

/// Recorded from Apple's SwiftUI: a subview gets the environment of the place it is put in, with what was written on it
/// over that. Its bodies that ran to list it keep the one they were written in.
@MainActor
@Suite struct PlacedEnvironmentTests {
    @Test func aSubviewGetsThePlacesEnvironment() {
        struct Probe: View {
            @State private var state = "s0"
            var body: some View {
                VStack {
                    Group(subviews: Group { Reader(name: "direct"); Boxed(name: "boxed"); Boxed(name: "own").environment(\.written, "own") }) { subviews in
                        ForEach(subviews) { $0.environment(\.written, "placed").environment(\.state1, state) }
                    }
                    ForEach(subviews: Boxed(name: "each")) { $0.modifier(Placing()) }
                    Group(subviews: Boxed(name: "stack")) { subviews in VStack { subviews[0] }.environment(\.written, "stack") }
                    Button("change") { state = "s1" }
                }
            }
        }
        let host = TestHost(Probe())
        #expect(Array(host.texts.prefix(5)) == ["direct - -", "boxed placed s0", "own own s0", "each modifier -", "stack stack -"])
        host.tap("change")
        #expect(Array(host.texts.prefix(5)) == ["direct - -", "boxed placed s1", "own own s1", "each modifier -", "stack stack -"])
    }

    @Test func aValueThatIsThereAlreadyIsNotWritten() {
        let host = TestHost(
            Group(subviews: Group { Boxed(name: "same").environment(\.written, "outer"); Boxed(name: "own").environment(\.written, "own") }) { subviews in
                VStack { ForEach(subviews) { $0.environment(\.written, "placed") } }
            }.environment(\.written, "outer"))
        #expect(host.texts == ["same placed -", "own own -"])
    }

    @Test func merging() {
        var base = EnvironmentValues()
        base.written = "base"
        var own = base, place = base
        #expect(place.merging(own).head === place.head)
        own.written = "own"
        #expect(place.merging(own).head === own.head)
        place.state1 = "place"
        #expect(place.merging(own).written == "own" && place.merging(own).state1 == "place")
        #expect(place.merging(base).head === place.head)
        #expect(place.merging(EnvironmentValues()).head === place.head)
    }
}

/// Recorded from Apple's SwiftUI on iOS and macOS: `.secondary` and the like are levels of the nearest style that isn't a
/// level itself.
@MainActor
@Suite struct ForegroundLevelTests {
    private func opacity<S: ShapeStyle>(_ style: S, in outer: AnyShapeStyle?...) -> Float {
        var environment = EnvironmentValues()
        for style in outer { environment.foregroundStyle = style.map { _InheritedForegroundStyle.storing($0, over: environment.foregroundStyle) } ?? nil }
        environment.foregroundStyle = _InheritedForegroundStyle.storing(style, over: environment.foregroundStyle)
        return ForegroundStyle()._resolveColor(in: environment).opacity
    }

    @Test func levelsAreOfTheColor() {
        let green = AnyShapeStyle(Color.green)
        #expect(opacity(HierarchicalShapeStyle.primary, in: green) == 1)
        #expect(opacity(HierarchicalShapeStyle.secondary, in: green) == 0.5)
        #expect(opacity(HierarchicalShapeStyle.tertiary, in: green) == 0.25)
        #expect(opacity(HierarchicalShapeStyle.quaternary, in: green) == 0.18)
        #expect(opacity(HierarchicalShapeStyle.secondary, in: green, AnyShapeStyle(HierarchicalShapeStyle.secondary)) == 0.5)
        #expect(opacity(HierarchicalShapeStyle.primary, in: AnyShapeStyle(HierarchicalShapeStyle.secondary)) == opacity(HierarchicalShapeStyle.primary))
        #expect(opacity(HierarchicalShapeStyle.primary, in: AnyShapeStyle(Color.secondary)) == opacity(HierarchicalShapeStyle.primary))
    }

    @Test func givenLevels() {
        var environment = EnvironmentValues()
        let levels = _ForegroundLevels([AnyShapeStyle(Color.green), AnyShapeStyle(Color.orange)], over: nil)
        environment.foregroundStyle = AnyShapeStyle(levels)
        let orange = Color.orange.resolve(in: environment)
        #expect(HierarchicalShapeStyle.secondary._resolveColor(in: environment) == orange)
        #expect(HierarchicalShapeStyle.quaternary._resolveColor(in: environment) == orange)
        environment.foregroundStyle = AnyShapeStyle(Color.red)
        #expect(HierarchicalShapeStyle.secondary._resolveColor(in: environment).opacity == 0.5)
        // The levels can be levels themselves (an SF Symbol's `.foregroundStyle(.primary, .secondary)`).
        environment.foregroundStyle = AnyShapeStyle(_ForegroundLevels([AnyShapeStyle(HierarchicalShapeStyle.secondary), AnyShapeStyle(HierarchicalShapeStyle.primary)], over: environment.foregroundStyle))
        #expect(HierarchicalShapeStyle.primary._resolveColor(in: environment).opacity == 0.5)
    }
}
