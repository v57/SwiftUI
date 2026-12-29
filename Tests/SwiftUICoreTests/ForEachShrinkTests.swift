import Observation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

@Observable
@MainActor
final class ShrinkingRows {
    var rows = ["a", "b", "c"]
    var suffix = ""
}

@Observable
@MainActor
final class RepeatedRows {
    struct Row: Identifiable { var id: String; var text: String }
    var rows = [Row(id: "a", text: "one"), Row(id: "b", text: "two"), Row(id: "a", text: "three")]
}

/// A ForEach whose rows read observable state that changes with the collection: a row can update before the list
/// does, from the shrunk data, where its last position is past the end.
@MainActor
@Suite struct ForEachShrinkTests {
    /// Measured on SwiftUI: every element shows, a repeated id with what the first one with it shows.
    @Test func repeatedIDsShowTheFirstAgain() {
        typealias Row = RepeatedRows.Row
        struct Screen: View {
            let model: RepeatedRows
            var body: some View {
                VStack { ForEach(model.rows) { Text($0.text) } }
                LazyVStack { ForEach(model.rows) { Text($0.text) } }
            }
        }
        let model = RepeatedRows()
        let host = TestHost(VStack { Screen(model: model) })
        #expect(host.texts == ["one", "two", "one", "one", "two", "one"])
        model.rows.append(Row(id: "a", text: "four"))
        host.flush()
        #expect(host.texts == ["one", "two", "one", "one", "one", "two", "one", "one"])
        model.rows = [Row(id: "a", text: "one"), Row(id: "c", text: "new")]
        host.flush()
        #expect(host.texts == ["one", "new", "one", "new"])
    }

    @Test func rowsUpdatingAsTheCollectionShrinks() {
        let model = ShrinkingRows()
        struct Screen: View {
            let model: ShrinkingRows
            var body: some View {
                VStack {
                    ForEach(model.rows, id: \.self) { row in
                        Text(row + model.suffix)
                    }
                }
            }
        }
        let host = TestHost(Screen(model: model))
        host.flush()
        #expect(host.texts.contains("c"))
        // "c" stays but moves up: its row must not read the old position past the end.
        model.rows.removeFirst()
        model.suffix = "!"
        host.flush()
        #expect(host.texts.contains("b!") && host.texts.contains("c!") && !host.texts.contains("a!"))
    }
}
