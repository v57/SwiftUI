import Foundation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

@MainActor
@Suite(.serialized)
struct AccessibilityTests {
    @Test func modifiersCombineOnTheNearestView() throws {
        let host = TestHost(
            Text("5").accessibilityLabel("Count").accessibilityValue("five").accessibilityHint("Items").accessibilityAddTraits(.isButton)
        )
        let properties = try #require(host.view(withText: "5")?.accessibility)
        #expect(properties.label == "Count" && properties.value == "five" && properties.hint == "Items")
        #expect(properties.traits == .isButton)
    }

    /// As recorded from SwiftUI: of two modifiers the outer one says the last word, and its actions come first.
    @Test func theOuterModifierWins() throws {
        let host = TestHost(VStack {
            Text("a").accessibilityLabel("in").accessibilityLabel("out").accessibilityAction(named: "In") {}.accessibilityAction(named: "Out") {}
            Text("b").accessibilityAddTraits(.isHeader).accessibilityRemoveTraits(.isHeader)
            Text("c").accessibilityRemoveTraits(.isHeader).accessibilityAddTraits(.isHeader)
        })
        let first = try #require(host.view(withText: "a")?.accessibility)
        #expect(first.label == "out" && first.actions.map(\.kind) == [.named("Out"), .named("In")])
        #expect(host.view(withText: "b")?.accessibility?.traits == [])
        #expect(host.view(withText: "c")?.accessibility?.traits == .isHeader)

        // The same across views: what a stack says is about each element in it.
        var inner = AccessibilityProperties(), outer = AccessibilityProperties()
        (inner.label, inner.value, inner.addedTraits) = ("in", "kept", .isHeader)
        (outer.label, outer.removedTraits) = ("out", .isHeader)
        let merged = inner.inside(outer)
        #expect(merged.label == "out" && merged.value == "kept" && merged.traits == [])
    }

    @Test func stacksBecomeGroupElements() throws {
        let host = TestHost(VStack { Text("A"); Text("B") }.accessibilityElement(children: .combine).accessibilityLabel("Pair"))
        let group = try #require(host.allViews.first { $0.accessibility?.children == .combine })
        #expect(group.content == .effect(.group))
        #expect(group.accessibility?.label == "Pair")
        #expect(host.view(withText: "A")?.accessibility == nil)  // consumed by the group
    }

    @Test func actionsUseTheLatestHandlers() throws {
        let log = ScrollLog()
        struct Screen: View {
            let log: ScrollLog
            @State var count = 0
            var body: some View {
                Text("n \(count)")
                    .accessibilityAction(named: "Bump") { count += 1; log.events.append("bump \(count)") }
                    .accessibilityAdjustableAction { direction in log.events.append("\(direction)") }
            }
        }
        let host = TestHost(Screen(log: log))
        func perform(_ kind: AccessibilityActionHandler.Kind) {
            host.allViews.compactMap(\.accessibility).flatMap(\.actions).first { $0.kind == kind }?.perform()
            host.flush()
        }
        perform(.named("Bump"))
        perform(.named("Bump"))
        perform(.adjust(.decrement))
        #expect(log.events == ["bump 1", "bump 2", "decrement"])
        #expect(host.texts == ["n 2"])
    }

    @Test func representationAndHidden() throws {
        let host = TestHost(VStack {
            Color.red.frame(width: 10, height: 10).accessibilityRepresentation { Button("Close") {} }
            Text("secret").accessibilityHidden(true)
        })
        let represented = try #require(host.allViews.first { $0.accessibility?.label == "Close" })
        #expect(represented.accessibility?.traits.contains(.isButton) == true)
        #expect(host.view(withText: "secret")?.accessibility?.isHidden == true)
    }

    /// A button of an icon alone still says what it does, and a control answers to the label beside it.
    @Test func labelsNameWhatShowsNoText() throws {
        let host = TestHost(VStack {
            Button {} label: { Label("Pull 3 commits", systemImage: "arrow.down").labelStyle(.iconOnly) }
            Button {} label: { Image(systemName: "arrow.up") }.help("Push")
            Toggle("Wi-Fi", isOn: .constant(true)).toggleStyle(.switch)
        })
        let names = host.allViews.compactMap { $0.accessibility?.label }
        #expect(names.contains("Pull 3 commits") && names.contains("Wi-Fi"))
        #expect(host.allViews.contains { $0.accessibility?.hint == "Push" })
    }

    /// Controls an app draws itself say what they stand for, with their state, and do it.
    @Test func representedControls() throws {
        struct DrawnSwitch: ToggleStyle {
            func makeBody(configuration: Configuration) -> some View {
                Color.red.frame(width: 10, height: 10)
                    .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
            }
        }
        struct Screen: View {
            @State var isOn = false
            @State var volume = 0.5
            var body: some View {
                Toggle("Wi-Fi", isOn: $isOn).toggleStyle(DrawnSwitch())
                Color.blue.frame(width: 10, height: 10).accessibilityRepresentation { Slider(value: $volume, in: 0...1) { Text("Volume") } }
                    .accessibilityValue("\(Int((volume * 100).rounded()))%")
            }
        }
        let host = TestHost(VStack { Screen() })
        func element(_ label: String) throws -> AccessibilityProperties {
            try #require(host.allViews.compactMap(\.accessibility).first { $0.label == label })
        }
        #expect(try element("Wi-Fi").isOn == false && element("Wi-Fi").traits.contains(.isToggle))
        try element("Wi-Fi").actions.first { $0.kind == .standard(.default) }?.perform()
        try element("Volume").actions.first { $0.kind == .adjust(.increment) }?.perform()
        host.flush()
        #expect(try element("Wi-Fi").isOn == true && element("Volume").value == "60%")
    }
}
