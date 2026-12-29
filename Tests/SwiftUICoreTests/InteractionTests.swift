import Foundation
import Observation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

@Observable
@MainActor
private final class SwitchingModel { var isOn = false; var number = 0 }

@Observable
final class InteractionModel {
    var flavor = "Vanilla"
    var mode = 0
    var log: [String] = []
    var tab = 0
    var selection: Int?
    var offset: CGSize = .zero
    var path: [Int] = []
}

@MainActor
@Suite(.serialized)
struct InteractionTests {
    @Test func sheetPresentsAndDismisses() {
        struct Screen: View {
            @State var shown = false
            var body: some View {
                Button("Open") { shown = true }
                    .sheet(isPresented: $shown) { SheetBody() }
            }
        }
        struct SheetBody: View {
            @Environment(\.dismiss) var dismiss
            var body: some View {
                VStack {
                    Text("In sheet")
                    Button("Close") { dismiss() }
                }
            }
        }
        let host = TestHost(Screen())
        #expect(!host.texts.contains("In sheet"))
        host.tap("Open")
        #expect(host.texts.contains("In sheet"))
        host.tap("Close")
        host.finishAnimations()
        #expect(!host.texts.contains("In sheet"))
        host.tap("Open")
        host.pressEscape()
        host.finishAnimations()
        #expect(!host.texts.contains("In sheet"))
    }

    @Test func alertButtonsRunAndDismiss() {
        struct Screen: View {
            @State var shown = false
            let model: InteractionModel
            var body: some View {
                Button("Ask") { shown = true }
                    .alert("Delete?", isPresented: $shown) {
                        Button("Delete", role: .destructive) { model.log.append("deleted") }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Gone forever")
                    }
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        host.tap("Ask")
        #expect(host.texts.contains("Delete?"))
        #expect(host.texts.contains("Gone forever"))
        host.tap("Delete")
        host.finishAnimations()
        #expect(model.log == ["deleted"])
        #expect(!host.texts.contains("Delete?"))
    }

    @Test func menuPickerSelectsOption() {
        struct Screen: View {
            @Bindable var model: InteractionModel
            var body: some View {
                Picker("Flavor", selection: $model.flavor) {
                    ForEach(["Vanilla", "Chocolate", "Strawberry"], id: \.self) { Text($0) }
                }
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        // The closed picker shows only the selected option.
        #expect(host.texts.filter { $0 == "Chocolate" }.isEmpty)
        host.tap("Vanilla")
        #expect(host.texts.contains("Chocolate")) // menu open
        host.tap("Chocolate")
        host.finishAnimations()
        #expect(model.flavor == "Chocolate")
        #expect(!host.texts.contains("Strawberry")) // menu closed
        #expect(host.texts.contains("Chocolate"))
    }

    @Test func segmentedAndRadioPickers() {
        struct Screen: View {
            @Bindable var model: InteractionModel
            var body: some View {
                VStack {
                    Picker("Mode", selection: $model.mode) {
                        Text("One").tag(0)
                        Text("Two").tag(1)
                    }
                    .pickerStyle(.segmented)
                    Picker("Radio", selection: $model.mode) {
                        Text("First").tag(0)
                        Text("Second").tag(1)
                    }
                    .pickerStyle(.radioGroup)
                }
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        host.tap("Two")
        #expect(model.mode == 1)
        host.tap("First")
        #expect(model.mode == 0)
    }

    @Test func menuButtonsRunActions() {
        struct Screen: View {
            let model: InteractionModel
            var body: some View {
                Menu("Actions") {
                    Button("Copy") { model.log.append("copy") }
                    Button("Paste") { model.log.append("paste") }
                }
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        host.tap("Actions")
        host.tap("Paste")
        host.finishAnimations()
        #expect(model.log == ["paste"])
        #expect(!host.texts.contains("Copy"))
    }

    @Test func contextMenu() {
        struct Screen: View {
            let model: InteractionModel
            var body: some View {
                Text("Row").contextMenu { Button("Remove") { model.log.append("removed") } }
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        host.secondaryClick("Row")
        host.tap("Remove")
        #expect(model.log == ["removed"])
    }

    @Test func navigationStackPushAndPop() {
        struct Screen: View {
            @Bindable var model: InteractionModel
            var body: some View {
                NavigationStack(path: $model.path) {
                    VStack {
                        NavigationLink("Go to 7", value: 7)
                    }
                    .navigationDestination(for: Int.self) { value in
                        Text("Detail \(value)").navigationTitle("Number \(value)")
                    }
                }
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        host.tap("Go to 7")
        #expect(model.path == [7])
        #expect(host.texts.contains("Detail 7"))
        // macOS: the title goes to the window title, the back button to the window toolbar.
        #expect(host.graph.navigationTitle == "Number 7")
        let back = host.graph.windowToolbar.items.first { $0.placement == .navigation }?.button
        #expect(back?.systemImage == "chevron.backward")
        back?.action()
        host.flush()
        #expect(model.path.isEmpty)
        #expect(host.graph.windowToolbar.items.isEmpty)
    }

    /// A link to a view, not a value, works over an app's own path, which keeps only its values.
    @Test func navigationStackPushesViewsOverItsPath() {
        struct Screen: View {
            @Bindable var model: InteractionModel
            var body: some View {
                NavigationStack(path: $model.path) {
                    NavigationLink("Go to 7", value: 7)
                        .navigationDestination(for: Int.self) { value in
                            NavigationLink("More on \(value)") { NavigationLink("Then 8", value: 8) }
                        }
                }
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        host.tap("Go to 7")
        host.tap("More on 7")
        #expect(host.texts.contains("Then 8"))
        #expect(model.path == [7])
        host.tap("Then 8")
        #expect(model.path == [7, 8])
        #expect(host.texts.contains("More on 8"))
        let back = { host.graph.windowToolbar.items.first { $0.placement == .navigation }?.button?.action(); host.flush() }
        back()
        #expect(model.path == [7])
        #expect(host.texts.contains("Then 8"))
        // Going back in the path takes the views over it along.
        model.path = []
        host.flush()
        #expect(!host.texts.contains("Then 8"))
        host.tap("Go to 7")
        #expect(!host.texts.contains("Then 8"))
    }

    @Test func navigationDestinationItemPushesAndClears() {
        struct Screen: View {
            @State var item: Int?
            var body: some View {
                NavigationStack {
                    Button("Show 3") { item = 3 }
                        .navigationDestination(item: $item) { value in
                            Text("Item \(value)")
                        }
                    Text(item.map { "selected \($0)" } ?? "none")
                }
            }
        }
        let host = TestHost(Screen())
        #expect(!host.texts.contains("Item 3"))
        host.tap("Show 3")
        #expect(host.texts.contains("Item 3"))
        #expect(host.texts.contains("selected 3"))
        // Popping the pushed level clears the binding.
        host.graph.windowToolbar.items.first { $0.placement == .navigation }?.button?.action()
        host.flush()
        host.finishAnimations()
        #expect(!host.texts.contains("Item 3"))
        #expect(host.texts.contains("none"))
    }

    @Test func keyboardShortcutsPressStyledButtons() {
        struct Bare: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label } }
        struct Screen: View {
            @State var log = ""
            @State var isOff = false
            var body: some View {
                VStack {
                    Button("Off") { log += "o" }.keyboardShortcut(.cancelAction).disabled(isOff)
                    Button("Cancel") { log += "c"; isOff = true }.buttonStyle(Bare()).keyboardShortcut(.cancelAction)
                    Button("OK") { log += "k"; isOff = true }.buttonStyle(Bare()).keyboardShortcut(isOff ? nil : .defaultAction)
                    Text("log \(log)")
                }
            }
        }
        let host = TestHost(Screen())
        #expect(host.graph.performKeyboardShortcut(.cancelAction))
        #expect(host.graph.performKeyboardShortcut(.defaultAction))
        host.flush()
        #expect(host.texts.contains("log ok"))
        // The disabled button passes its shortcut on; the one that lost its shortcut has none.
        #expect(host.graph.performKeyboardShortcut(.cancelAction))
        #expect(!host.graph.performKeyboardShortcut(.defaultAction))
        host.flush()
        #expect(host.texts.contains("log okc"))
    }

    @Test func textEditorTakesTheHeightItIsOffered() {
        @MainActor final class Heights { var values: [CGFloat] = [] }
        let heights = Heights()
        _ = TestHost(VStack {
            ForEach([19, 60], id: \.self) { height in
                Color.red.frame(width: 80, height: CGFloat(height)).overlay {
                    TextEditor(text: .constant("Hi")).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.values.append($0) }
                }
            }
        })
        #expect(heights.values.sorted() == [19, 60])
    }

    /// As recorded from Apple's SwiftUI: lifecycle modifiers on a group belong to the group, not to each of its views.
    @Test func lifecycleModifiersBelongToTheGroup() {
        @MainActor final class Log { var events: [String: String] = [:]; func add(_ key: String, _ event: String) { events[key, default: ""] += event } }
        struct Switching: View {
            let model: SwitchingModel, log: Log, key: String
            var body: some View {
                Group { if model.isOn { Text("On") } else { Text("Off") } }
                    .onAppear { log.add(key, "A") }
                    .onDisappear { log.add(key, "D") }
                    .onChange(of: model.number, initial: true) { log.add(key, "\($1)") }
            }
        }
        struct Screen: View {
            let model: SwitchingModel, log: Log
            var body: some View {
                VStack {
                    Switching(model: model, log: log, key: "list")
                    Switching(model: model, log: log, key: "one").frame(width: 50)
                    AnyView(Switching(model: model, log: log, key: "any")).frame(width: 50)
                    if model.number < 2 { Switching(model: model, log: log, key: "leaving") }
                    Group { Text("a"); Text("b") }.onAppear { log.add("two", "A") }
                    ForEach(0..<3) { Text("\($0)") }.onAppear { log.add("each", "A") }
                    Group { if model.isOn { Text("Late") } }.onAppear { log.add("late", "A") }.onDisappear { log.add("late", "D") }
                }
            }
        }
        let model = SwitchingModel(), log = Log()
        let host = TestHost(Screen(model: model, log: log))
        #expect(log.events["list"].map { Set($0) } == Set("A0"))
        #expect(log.events["two"] == "A")
        #expect(log.events["each"] == "A")
        #expect(log.events["late"] == nil)
        let initial = log.events
        model.isOn = true
        host.flush()
        #expect(log.events["late"] == "A")
        model.isOn = false
        host.flush()
        host.finishAnimations()
        #expect(log.events["late"] == "AD")
        for key in ["list", "one", "any", "leaving", "two", "each"] { #expect(log.events[key] == initial[key], "\(key)") }
        model.number = 2
        host.flush()
        host.finishAnimations()
        for key in ["list", "one", "any"] { #expect(log.events[key] == initial[key]! + "2", "\(key)") }
        #expect(log.events["leaving"]?.last == "D")
        #expect(log.events["leaving"]?.filter { $0 == "D" }.count == 1)
    }

    @Test func verticalTextFieldGrowsWithinLineLimit() {
        struct Screen: View {
            @Bindable var model: InteractionModel
            var body: some View {
                TextField("Prompt", text: $model.flavor, axis: .vertical)
                    .lineLimit(3...5)
                    .font(.system(size: 10))
                    .frame(width: 200)
            }
        }
        let model = InteractionModel()
        model.flavor = ""
        let host = TestHost(Screen(model: model))
        func height() -> CGFloat? {
            host.allViews.first { if case .textField = $0.content { true } else { false } }?.frame.height
        }
        // Headless metrics: 12pt lines, 22pt single-line field (10pt of bezel insets).
        #expect(height() == CGFloat(3 * 12 + 10))
        model.flavor = "1\n2\n3\n4"
        host.flush()
        #expect(height() == CGFloat(4 * 12 + 10))
        model.flavor = "1\n2\n3\n4\n5\n6\n7"
        host.flush()
        #expect(height() == CGFloat(5 * 12 + 10))
    }

    @Test func tabViewSwitchesContent() {
        struct Screen: View {
            @Bindable var model: InteractionModel
            var body: some View {
                TabView(selection: $model.tab) {
                    Text("Home content").tabItem { Text("Home") }.tag(0)
                    Text("Settings content").tabItem { Text("Settings") }.tag(1)
                }
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        #expect(host.texts.contains("Home content"))
        #expect(!host.texts.contains("Settings content"))
        host.tap("Settings")
        #expect(model.tab == 1)
        #expect(host.texts.contains("Settings content"))
        #expect(!host.texts.contains("Home content"))
    }

    @Test func listSelection() {
        struct Screen: View {
            @Bindable var model: InteractionModel
            var body: some View {
                List(selection: $model.selection) {
                    ForEach(1...3, id: \.self) { Text("Item \($0)") }
                }
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        host.tap("Item 2")
        #expect(model.selection == 2)
    }

    @Test func dragGestureUpdatesState() {
        struct Screen: View {
            @Bindable var model: InteractionModel
            @GestureState var dragging = false
            var body: some View {
                Text(dragging ? "dragging" : "idle")
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .updating($dragging) { _, state, _ in state = true }
                            .onEnded { model.offset = $0.translation }
                    )
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        host.drag("idle", by: CGSize(width: 40, height: 10))
        #expect(model.offset == CGSize(width: 40, height: 10))
        #expect(host.texts.contains("idle")) // @GestureState resets when the gesture ends
    }

    @Test func tapGestureWithLocation() {
        struct Screen: View {
            let model: InteractionModel
            var body: some View {
                Color.blue.frame(width: 50, height: 50)
                    .overlay(Text("target"))
                    .onTapGesture { location in model.log.append("tap \(Int(location.x))") }
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        host.tap("target")
        #expect(model.log.count == 1)
    }

    /// An update between the taps doesn't start the count over, and the action is the latest update's.
    @Test func doubleTapGesturesTakeTwoTaps() {
        struct Screen: View {
            let model: InteractionModel
            var body: some View {
                let width = Int(model.offset.width)
                VStack {
                    Text("located").onTapGesture(count: 2) { _ in model.log.append("located \(width)") }
                    Text("plain").gesture(TapGesture(count: 2).onEnded { model.log.append("plain \(width)") })
                }
            }
        }
        for name in ["located", "plain"] {
            let model = InteractionModel()
            let host = TestHost(Screen(model: model))
            host.tap(name)
            #expect(model.log.isEmpty)
            model.offset.width = 7
            host.flush()
            host.tap(name)
            #expect(model.log == ["\(name) 7"])
            host.tap(name)
            #expect(model.log.count == 1)
        }
    }

    /// What a screen reader can do in the finger's place: one tap, on its own or beside other gestures.
    @Test func gesturesSayWhetherATapDoesSomething() {
        #expect(TapGesture()._takesTap)
        #expect(SpatialTapGesture().onEnded { _ in }._takesTap)
        #expect(TapGesture().onEnded {}.simultaneously(with: DragGesture())._takesTap)
        #expect(!TapGesture(count: 2).onEnded {}._takesTap)
        #expect(!DragGesture().onChanged { _ in }._takesTap)
        #expect(!LongPressGesture().sequenced(before: DragGesture())._takesTap)
    }

    /// A row whose tap selects it hears the taps its own double tap and the buttons in it take, in its coordinates.
    @Test func simultaneousGesturesHearTheViewsInside() {
        struct Screen: View {
            let model: InteractionModel
            var body: some View {
                HStack(spacing: 0) {
                    Color.red.frame(width: 100, height: 20)
                    Button { model.log.append("button") } label: { Text("Delete").frame(width: 60, height: 20) }
                        .buttonStyle(.plain)
                    Text("name").frame(width: 60, height: 20)
                }
                .onTapGesture(count: 2) { _ in model.log.append("double") }
                .simultaneousGesture(SpatialTapGesture().onEnded { model.log.append("row \(Int($0.location.x))") })
                .gesture(TapGesture().onEnded { model.log.append("outer") })
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        host.tap("Delete")
        #expect(model.log == ["row 130", "button"])
        model.log = []
        host.tap("name")
        host.tap("name")
        #expect(model.log == ["row 110", "row 110", "double"])
    }

    /// Lifting one finger ends the pinch; the drag beside it goes on with the other, and no tap comes of it.
    @Test func pinchesMagnifyAndTurn() {
        struct Screen: View {
            let model: InteractionModel
            @GestureState var pinch: CGFloat = 1
            @GestureState var drag = CGSize.zero
            var body: some View {
                Text("page").frame(width: 200, height: 200)
                    .gesture(
                        MagnifyGesture()
                            .updating($pinch) { value, state, _ in state = value.magnification }
                            .onEnded { model.log.append("zoomed \($0.magnification)") }
                            .simultaneously(with: DragGesture(minimumDistance: 8)
                                .updating($drag) { value, state, _ in state = value.translation }
                                .onEnded { model.log.append("dragged \(Int($0.translation.width))") }))
                Text("pinch \(Int(pinch * 10)) drag \(Int(drag.width))")
                Text("dial").gesture(RotateGesture().onEnded { model.log.append("turned \(Int($0.rotation.degrees))") })
                Text("tap").gesture(TapGesture().onEnded { model.log.append("tapped") })
            }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        host.pinch("page", magnification: 2) {
            #expect(model.log == ["zoomed 2.0"])
            #expect(host.view(withText: "pinch 10 drag 0") != nil)
        }
        #expect(model.log == ["zoomed 2.0", "dragged 30"])
        #expect(host.view(withText: "pinch 10 drag 0") != nil)
        model.log = []
        host.pinch("dial", magnification: 1, degrees: 90)
        host.pinch("tap", magnification: 1.5)
        #expect(model.log == ["turned 90"])
        host.pinch("page", magnification: 3)
        #expect(model.log == ["turned 90", "zoomed 3.0", "dragged 30"])
    }

    @Test func controlsBoundToObservableModelsUpdate() {
        struct Screen: View {
            @Bindable var model: InteractionModel
            var body: some View { TextField("Flavor", text: $model.flavor) }
        }
        let model = InteractionModel()
        let host = TestHost(Screen(model: model))
        model.flavor = "Mango"
        host.flush()
        let field = host.allViews.first { if case .textField = $0.content { return true }; return false }
        guard case .textField(let resolved)? = field?.content else { Issue.record("no field"); return }
        #expect(resolved.text == "Mango")
    }

    @Test func preferencesReachAncestors() {
        struct Width: PreferenceKey {
            static let defaultValue: CGFloat = 0
            static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
        }
        struct Screen: View {
            @State var width: CGFloat = 0
            var body: some View {
                VStack {
                    VStack {
                        ForEach(["a", "bbbbbb"], id: \.self) { label in
                            Text(label).background(GeometryReader { proxy in
                                Color.clear.preference(key: Width.self, value: proxy.size.width)
                            })
                        }
                    }
                    .onPreferenceChange(Width.self) { width = $0 }
                    Text("max \(Int(width))")
                }
            }
        }
        let host = TestHost(Screen())
        #expect(host.texts.contains("max 39")) // 6 chars × 6.5pt, rounded up
    }

    /// A container combines every requested preference key in one attribute: requesting more
    /// keys costs the readers' attributes, not an attribute per key in every container below.
    @Test func containersCombineRequestedKeysTogether() {
        struct K1: PreferenceKey { static let defaultValue = 0; static func reduce(value: inout Int, nextValue: () -> Int) { value += nextValue() } }
        struct K2: PreferenceKey { static let defaultValue = 0; static func reduce(value: inout Int, nextValue: () -> Int) { value += nextValue() } }
        struct K3: PreferenceKey { static let defaultValue = 0; static func reduce(value: inout Int, nextValue: () -> Int) { value += nextValue() } }
        struct Content: View {
            var body: some View {
                VStack {
                    ForEach(0..<20, id: \.self) { row in
                        HStack { Text("a"); VStack { Text("b"); Text("c") } }.preference(key: K1.self, value: row)
                    }
                }
            }
        }
        @MainActor func attributes(_ view: some View) -> Int { TestHost(view).graph.graph.liveAttributeCount }
        var total = 0
        let one = attributes(Content().onPreferenceChange(K1.self) { total = $0 })
        let three = attributes(Content().onPreferenceChange(K1.self) { total = $0 }.onPreferenceChange(K2.self) { _ in }.onPreferenceChange(K3.self) { _ in })
        // Two more readers (an observer, a modifier projection and a typed value each).
        #expect(three - one < 10)
        #expect(total == 190)
    }
}
