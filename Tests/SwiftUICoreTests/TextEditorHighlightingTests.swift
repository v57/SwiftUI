import Foundation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

@MainActor private final class Asked { var texts: [String] = [] }

private struct Editor: View {
    let asked: Asked
    @State private var text = "a 😀 let b"
    @State private var theme = 1

    var body: some View {
        VStack {
            TextEditor(text: $text)
                .textEditorHighlighting(theme) { text in
                    asked.texts.append(text)
                    let word = (text as NSString).range(of: "let")
                    guard word.location != NSNotFound else { return [] }
                    let range = word.location..<(word.location + word.length)
                    return [
                        TextEditorRun(range: range, color: theme == 1 ? .red : .blue, isBold: true),
                        TextEditorRun(range: 0..<1, color: .green),
                        TextEditorRun(range: 0..<900, color: .green),
                    ]
                }
            Button("theme") { theme = 2 }
        }
    }
}

@MainActor
struct TextEditorHighlightingTests {
    @Test func runs() throws {
        let asked = Asked()
        let host = TestHost(Editor(asked: asked))
        func view() throws -> (HeadlessView, ResolvedTextField) {
            for view in host.allViews { if case .textField(let field) = view.content { return (view, field) } }
            throw CocoaError(.featureUnsupported)
        }
        var (editor, field) = try view()
        // The colors by scalars (the emoji is one), the rest by UTF-16; a run past the end is left out.
        #expect(field.foregroundRuns.map(\.range) == [4..<7, 0..<1])
        #expect(field.styleRuns.map(\.range) == [5..<8])
        #expect(field.styleRuns.first?.isBold == true)
        let red = field.foregroundRuns[0].color

        // Typing asks again, once for each text.
        editor.node?.actions.setText?("let c")
        host.flush()
        (editor, field) = try view()
        #expect(field.foregroundRuns.map(\.range) == [0..<3, 0..<1])
        #expect(asked.texts == ["a 😀 let b", "let c"])

        // So does another id, for the same text.
        host.tap("theme")
        (_, field) = try view()
        #expect(field.foregroundRuns[0].color != red)
        #expect(asked.texts == ["a 😀 let b", "let c", "let c"])
    }
}
