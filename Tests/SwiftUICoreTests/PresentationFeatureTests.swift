import Foundation
import Observation
import Testing
import UniformTypeIdentifiers
@testable import _SwiftUICore
import SwiftUIHeadless

@MainActor @Observable
private final class LockModel {
    var locked = false
    var first = true
    var second = false
    var presses = 0
}

@MainActor
@Suite(.serialized)
struct PresentationFeatureTests {
    /// In a window of a compact width (a phone's) a split view shows one column at a time, with a way back.
    @Test func splitViewCollapsesIntoAStackInACompactWidth() {
        struct Detail: View {
            @Environment(\.isPresented) private var isPresented
            @Environment(\.dismiss) private var dismiss
            var body: some View { Button(isPresented ? "back" : "detail") { dismiss() } }
        }
        struct Screen: View {
            @State private var column = NavigationSplitViewColumn.sidebar
            var body: some View {
                NavigationSplitView(preferredCompactColumn: $column) {
                    Button("open") { column = .detail }
                } detail: { Detail() }
            }
        }
        let wide = TestHost(Screen(), size: CGSize(width: 900, height: 600))
        #expect(wide.texts.contains("open") && wide.texts.contains("detail"))

        let phone = TestHost(Screen().environment(\.horizontalSizeClass, .compact), size: CGSize(width: 390, height: 700))
        #expect(phone.texts.contains("open") && !phone.texts.contains("detail") && !phone.texts.contains("back"))
        #expect(phone.view(withText: "open")!.absoluteFrame.midX == 195)
        phone.tap("open")
        phone.flush()
        #expect(phone.texts.contains("back"))
        phone.tap("back")
        phone.advance(by: 1)
        #expect(!phone.texts.contains("back"))
    }

    @Test func fileDialogOptionsReachTheRequest() {
        var requests: [FileDialogRequest] = []
        struct Screen: View {
            @State var importing = true
            var body: some View {
                Text("x")
                    .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText]) { _ in }
                    .fileDialogMessage("Pick a note")
                    .fileDialogConfirmationLabel("Use")
                    .fileDialogDefaultDirectory(URL(fileURLWithPath: "/tmp"))
                    .fileDialogBrowserOptions([.includeHiddenFiles])
            }
        }
        let host = TestHost(Screen().environment(\._fileDialogs, FileDialogPresenter { request, completion in
            requests.append(request)
            completion(nil)
        }))
        host.flush()
        #expect(requests.count == 1)
        let options = requests.first?.options
        #expect(options?.message == "Pick a note" && options?.confirmationLabel == "Use")
        #expect(options?.defaultDirectory?.path == "/tmp" && options?.showsHiddenFiles == true)
    }

    /// A sheet's toolbar actions show along its bottom edge (as on macOS), follow its state, and stay out of the
    /// window's toolbar.
    @Test func sheetToolbarActionsShowInTheSheet() {
        struct Screen: View {
            @State var shown = true
            var body: some View {
                Text("base")
                    .toolbar { Button("Window Item") {} }
                    .sheet(isPresented: $shown) { Form() }
            }
        }
        struct Form: View {
            @Environment(\.dismiss) private var dismiss
            @State private var name = ""
            var body: some View {
                NavigationStack {
                    TextField("Name", text: $name)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                            ToolbarItem(placement: .confirmationAction) { Button(name.isEmpty ? "Add" : "Add \(name)") {} }
                        }
                }
            }
        }
        let host = TestHost(Screen())
        host.flush()
        #expect(host.texts.contains("Cancel") && host.texts.contains("Add"))
        #expect(host.graph.windowToolbar.items.map(\.button?.title) == ["Window Item"])
        host.tap("Cancel")
        host.finishAnimations()
        #expect(!host.texts.contains("Cancel"))
    }

    /// A full-screen cover fills the window and hides its toolbar while it's up.
    @Test func fullScreenCoverFillsTheWindow() {
        struct Screen: View {
            @State var shown = false
            var body: some View {
                Button("Open") { shown = true }
                    .fullScreenCover(isPresented: $shown) {
                        Color.black.overlay { Button("Close") { shown = false } }
                            .onGeometryChange(for: CGSize.self) { $0.size } action: { Box.size = $0 }
                    }
            }
        }
        enum Box { @MainActor static var size = CGSize.zero }
        let host = TestHost(Screen(), size: CGSize(width: 500, height: 400))
        #expect(host.graph.windowConfiguration.isToolbarHidden != true)
        host.tap("Open")
        host.finishAnimations()
        #expect(Box.size == CGSize(width: 500, height: 400))
        #expect(host.graph.windowConfiguration.isToolbarHidden == true)
        host.tap("Close")
        host.finishAnimations()
        #expect(!host.texts.contains("Close"))
        #expect(host.graph.windowConfiguration.isToolbarHidden != true)
    }

    /// A window cover (an app's lock screen) stays above a sheet, also one presented under it, takes the keys and hides
    /// what's under it from screen readers.
    @Test func windowCoverHidesSheetsAndKeys() {
        struct Screen: View {
            @Bindable var model: LockModel
            var body: some View {
                Button("base") { model.presses += 1 }.keyboardShortcut("b")
                    .sheet(isPresented: $model.first) { Text("first") }
                    .sheet(isPresented: $model.second) { Text("second") }
                    ._windowCover(isPresented: model.locked) { Text("locked") }
            }
        }
        let model = LockModel()
        let host = TestHost(Screen(model: model))
        host.flush()
        func isHidden(_ text: String) -> Bool {
            var view = host.view(withText: text)
            while let current = view {
                if current.accessibility?.isHidden == true { return true }
                view = current.superview
            }
            return false
        }
        #expect(host.graph.performKeyboardShortcut(KeyboardShortcut("b")) && model.presses == 1)
        model.locked = true
        host.flush()
        #expect(host.texts.last == "locked" && host.graph.isCovered)
        model.second = true
        host.flush()
        host.finishAnimations()
        #expect(host.texts.contains("second") && host.texts.last == "locked")
        #expect(!host.graph.performKeyboardShortcut(KeyboardShortcut("b")) && model.presses == 1)
        #expect(!host.graph.dismissTopPresentation() && model.first)
        #expect(isHidden("base") && isHidden("first") && isHidden("second") && !isHidden("locked"))
        model.locked = false
        host.flush()
        #expect(!host.texts.contains("locked") && !host.graph.isCovered && !isHidden("second") && !isHidden("base"))
        #expect(isHidden("first"))  // under the second sheet
    }

    /// A menu opened in a sheet with toolbar actions (a picker in a form) picks its option: the presentation layer
    /// lays out both, so the menu reads its presenter's frame from the last update (it was a cycle).
    @Test func pickerMenuInASheetWithActions() {
        struct Screen: View {
            @State var shown = true
            var body: some View {
                Text("base").sheet(isPresented: $shown) { Form() }
            }
        }
        struct Form: View {
            @State private var method = "Key"
            var body: some View {
                NavigationStack {
                    Picker("Method", selection: $method) {
                        Text("Key").tag("Key")
                        Text("Password").tag("Password")
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Connect \(method)") {} }
                    }
                }
            }
        }
        let host = TestHost(Screen())
        host.flush()
        #expect(host.texts.contains("Connect Key"))
        host.tap("Key")
        host.finishAnimations()
        host.tap("Password")
        host.finishAnimations()
        #expect(host.texts.contains("Connect Password"))
    }

    /// A popover of a view in a scrolled scroll view beside another column opens under it, where it is on screen.
    @Test func popoverOpensAtItsViewInAScrollView() throws {
        struct Screen: View {
            @State var shown = false
            var body: some View {
                HStack(spacing: 0) {
                    Color.red.frame(width: 200)
                    ScrollView {
                        VStack(spacing: 0) {
                            Color.blue.frame(height: 300)
                            Button("Open") { shown = true }.frame(width: 100, height: 20)
                                .popover(isPresented: $shown) {
                                    Text("Card").frame(width: 100, height: 30).presentationBackground(.clear)
                                }
                            Color.blue.frame(height: 900)
                        }
                    }
                }
            }
        }
        let host = TestHost(Screen(), size: CGSize(width: 600, height: 400))
        host.scroll(to: CGPoint(x: 0, y: 200))
        let trigger = try #require(host.view(withText: "Open")).absoluteFrame
        host.tap("Open")
        host.finishAnimations()
        let card = try #require(host.view(withText: "Card")).absoluteFrame
        #expect(abs(card.midX - 400) < 1)
        // The scroll view shows its content 200 pt up.
        #expect(card.minY > trigger.maxY - 200 && card.minY < trigger.maxY - 200 + 40, "\(card) \(trigger)")
    }

    @Test func dialogIconSeverityAndSuppression() {
        struct Screen: View {
            @State var shown = true
            @State var suppressed = false
            var body: some View {
                Text("x")
                    .alert("Delete?", isPresented: $shown) { Button("OK") {} }
                    .dialogSeverity(.critical)
                    .dialogSuppressionToggle(isSuppressed: $suppressed)
            }
        }
        let host = TestHost(Screen())
        host.flush()
        #expect(host.texts.contains("Do not show this message again"))
        let images = host.allViews.compactMap { view -> String? in
            if case .image(let image) = view.content, case .system(let name) = image.source { return name } else { return nil }
        }
        #expect(images.contains("exclamationmark.triangle.fill"))
    }

    @Test func interactiveDismissCanBeBlockedOrConfirmed() {
        struct Screen: View {
            @State var blocked = true
            @State var confirmed = true
            var body: some View {
                VStack {
                    Text("base")
                }
                .sheet(isPresented: $blocked) { Text("locked").interactiveDismissDisabled() }
            }
        }
        let host = TestHost(Screen())
        host.flush()
        #expect(host.texts.contains("locked"))
        host.pressEscape()
        host.finishAnimations()
        #expect(host.texts.contains("locked"))

        struct Confirming: View {
            @State var shown = true
            var body: some View {
                Text("base").sheet(isPresented: $shown) {
                    Text("editing").dismissalConfirmationDialog("Discard changes?", shouldPresent: true) {
                        Button("Discard", role: .destructive) { shown = false }
                    }
                }
            }
        }
        let confirming = TestHost(Confirming())
        confirming.flush()
        confirming.pressEscape()
        confirming.finishAnimations()
        #expect(confirming.texts.contains("Discard changes?"))
        #expect(confirming.texts.contains("editing"))
    }

    @Test func sheetBoundToAnObservableModelDismisses() {
        // The presenter's body doesn't read the flag (only makes a binding to it), so only observing it from the
        // presentation notices the dismissal.
        struct Screen: View {
            @State var window = PresentationWindowState()
            var body: some View {
                @Bindable var window = window
                Text("base").sheet(isPresented: $window.isWelcomeShown) { Text("welcome") }
            }
        }
        let host = TestHost(Screen())
        host.flush()
        #expect(host.texts.contains("welcome"))
        host.pressEscape()
        host.finishAnimations()
        #expect(!host.texts.contains("welcome"))
    }

    @Test func sheetAppearanceFromContent() {
        struct Screen: View {
            @State var shown = true
            var body: some View {
                Text("base").sheet(isPresented: $shown) {
                    Text("sheet").presentationCornerRadius(20).presentationSizing(.form)
                }
            }
        }
        let host = TestHost(Screen(), size: CGSize(width: 900, height: 700))
        host.flush()
        let sheet = host.view(withText: "sheet")
        var container = sheet?.superview
        var widths: [CGFloat] = []
        while let view = container { widths.append(view.frame.width); container = view.superview }
        #expect(widths.contains { $0 >= 500 })
    }

    @Test func alertFromAnErrorBinding() {
        struct Failure: LocalizedError { var errorDescription: String? { "Upload failed" } }
        struct Screen: View {
            @State var error: Failure? = Failure()
            var body: some View {
                Text(error == nil ? "cleared" : "failing")
                    .alert(error: $error) { Button("Retry") {} }
            }
        }
        let host = TestHost(Screen())
        host.flush()
        #expect(host.texts.contains("Upload failed") && host.texts.contains("Retry"))
        host.tap("Retry")
        host.finishAnimations()
        #expect(host.texts.contains("cleared") && !host.texts.contains("Upload failed"))
    }

    @Test func confirmationDialogPresentingDataAndItemAlerts() {
        struct Screen: View {
            @State var asking = true
            @State var item: String? = "notes.txt"
            var body: some View {
                VStack {
                    Text("a").confirmationDialog(Text("Remove"), isPresented: $asking, presenting: "draft.md") { name in
                        Button("Delete \(name)", role: .destructive) {}
                    } message: { name in Text("\(name) will be gone") }
                    Text("b").alert("Open", item: $item) { name in Button("Open \(name)") {} }
                }
            }
        }
        let host = TestHost(Screen())
        host.flush()
        #expect(host.texts.contains("Delete draft.md") && host.texts.contains("draft.md will be gone") && host.texts.contains("Cancel"))
        #expect(host.texts.contains("Open notes.txt"))
    }
}

@Observable final class PresentationWindowState { var isWelcomeShown = true }

@MainActor
struct TapCountTests {
    @Test func doubleTapNeedsTwoClicksWithinTheInterval() {
        let target = ObjectIdentifier(NSObject())
        #expect(!TapCounter.register(target, required: 2, now: 10))
        #expect(TapCounter.register(target, required: 2, now: 10.3))
        // Too slow: the second click starts over.
        #expect(!TapCounter.register(target, required: 2, now: 20))
        #expect(!TapCounter.register(target, required: 2, now: 20.9))
        #expect(TapCounter.register(target, required: 2, now: 21.1))
        // A single tap fires on every click.
        #expect(TapCounter.register(target, required: 1, now: 30))
    }
}
