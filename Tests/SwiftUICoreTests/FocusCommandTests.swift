import Foundation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

struct SelectedNoteKey: FocusedValueKey { typealias Value = String }
struct SceneTitleKey: FocusedValueKey { typealias Value = String }

extension FocusedValues {
    var selectedNote: String? {
        get { self[SelectedNoteKey.self] }
        set { self[SelectedNoteKey.self] = newValue }
    }
    var sceneTitle: String? {
        get { self[SceneTitleKey.self] }
        set { self[SceneTitleKey.self] = newValue }
    }
}

struct FocusedReader: View {
    @FocusedValue(\.selectedNote) var note
    @FocusedValue(\.sceneTitle) var title
    var body: some View { Text("note \(note ?? "-") title \(title ?? "-")") }
}

/// A row that follows its field's focus, around a field its app focuses by name
private struct FocusForm: View {
    enum Field { case name, port }
    struct Row<Content: View>: View {
        let title: String
        @ViewBuilder var content: Content
        @FocusState private var isFocused: Bool
        var body: some View {
            VStack {
                Button("\(title) \(isFocused ? "ring" : "-")") { isFocused = true }
                content.focused($isFocused)
            }
        }
    }

    @FocusState private var field: Field?
    var body: some View {
        VStack {
            Row(title: "name") { TextField("n", text: .constant("")).focused($field, equals: .name) }
            Row(title: "port") { TextField("p", text: .constant("")).focused($field, equals: .port) }
            Button(field.map { "\($0)" } ?? "none") { field = nil }
            Button("next") { field = .port }
        }
    }
}

@MainActor
@Suite(.serialized)
struct FocusCommandTests {
    @Test func focusedAroundFocused() {
        let host = TestHost(FocusForm())
        func fields() -> [HeadlessView] { host.allViews.filter { if case .textField = $0.content { true } else { false } } }
        func wanted() -> [Bool] { fields().map { if case .textField(let field) = $0.content { field.wantsFocus } else { false } } }
        func answer(_ index: Int, _ focused: Bool) {
            fields()[index].node?.actions.focusChanged?(focused)
            host.flush()
        }
        #expect(wanted() == [false, false])

        // The user taps a field: both follow.
        answer(0, true)
        #expect(host.texts.contains("name ring") && host.texts.contains("name"))
        #expect(wanted() == [true, false])

        // The app lets go of it.
        host.tap("name")
        #expect(wanted() == [false, false])
        answer(0, false)
        #expect(host.texts.contains("name -") && host.texts.contains("none"))

        // The row focuses its field, and the app hears.
        host.tap("port -")
        #expect(wanted() == [false, true])
        answer(1, true)
        #expect(host.texts.contains("port ring") && host.texts.contains("port"))

        // The app moves it on.
        answer(1, false)
        answer(0, true)
        host.tap("next")
        #expect(wanted() == [false, true])
        answer(0, false)
        answer(1, true)
        #expect(host.texts.contains("port ring") && host.texts.contains("name -") && host.texts.contains("port"))
        #expect(wanted() == [false, true])
    }

    @Test func focusedValuesFollowFocus() throws {
        let host = TestHost(VStack {
            FocusedReader()
            Text("editor").focusable().focusedValue(\.selectedNote, "A")
            Text("other").focusable()
        }.focusedSceneValue(\.sceneTitle, "Doc"))
        FocusedValuesCenter.shared.activate(host.graph)
        host.flush()
        #expect(host.texts.first == "note - title Doc")
        // Focus the editor: its focused value becomes visible.
        let editor = try #require(host.allViews.first { view in
            if case .effect(.focusable) = view.content { return view.children.contains { $0.text == "editor" } }
            return false
        })
        host.graph.setFocusedNode(editor.node)
        host.flush()
        #expect(host.texts.first == "note A title Doc")
        let other = try #require(host.allViews.first { view in
            if case .effect(.focusable) = view.content { return view.children.contains { $0.text == "other" } }
            return false
        })
        host.graph.setFocusedNode(other.node)
        host.flush()
        #expect(host.texts.first == "note - title Doc")
    }

    #if canImport(ObjectiveC) && canImport(CoreTransferable)
    @Test func commandsReachTheirHandlers() {
        let log = ScrollLog()
        var written: [Any] = []
        let host = TestHost(VStack {
            Text("doc")
                .copyable(["copied text"])
                .onCommand(Selector(("archive:"))) { log.events.append("archive") }
        }.environment(\._pasteboard, PasteboardWriter { written = $0 }))
        #expect(host.graph.canHandleCommand("copy:"))
        #expect(host.graph.canHandleCommand("archive:"))
        #expect(!host.graph.canHandleCommand("cut:"))
        host.graph.handleCommand("copy:")
        host.graph.handleCommand("archive:")
        #expect(written as? [String] == ["copied text"])
        #expect(log.events == ["archive"])
    }
    #endif

    @Test func modifierKeysAndHaptics() {
        let log = ScrollLog()
        var played: [SensoryFeedback] = []
        struct Screen: View {
            let log: ScrollLog
            @State var count = 0
            var body: some View {
                Button("bump \(count)") { count += 1 }
                    .onModifierKeysChanged(mask: .option, initial: false) { _, new in log.events.append(new.contains(.option) ? "option down" : "option up") }
                    .sensoryFeedback(.increase, trigger: count)
            }
        }
        let host = TestHost(Screen(log: log).environment(\._haptics, HapticPerformer { played.append($0) }))
        host.graph.handleModifierFlags([.option, .shift])
        host.graph.handleModifierFlags([.shift])
        #expect(log.events == ["option down", "option up"])
        host.tap("bump 0")
        #expect(played == [.increase])
    }

    @Test func pointerAndFocusEffectsReachRenderTree() {
        let host = TestHost(VStack {
            Text("link").pointerStyle(.link)
            Text("field").focusable().focusEffectDisabled()
        })
        let effects = host.allViews.compactMap { view -> DisplayEffect? in
            if case .effect(let effect) = view.content { return effect } else { return nil }
        }
        #expect(effects.contains(.pointer(.link, hidden: false)))
        #expect(effects.contains(.focusable(wantsFocus: false, showsFocusRing: false)))
    }
}
