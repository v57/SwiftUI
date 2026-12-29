import Foundation
import Observation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

/// What a representable updates for. Recorded from Apple's SwiftUI (an NSViewRepresentable each): the bindings, state and
/// observable objects its make and update read, and nothing it holds unread.
@MainActor
struct RepresentableTests {
    @Observable final class Model {
        var inUpdate = 0
        var inMake = 0
        var unread = 0
    }

    final class Provider: _PlatformViewProvider {
        let platformView: AnyObject = NSObject()
        func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { CGSize(width: 10, height: 10) }
        func dismantle() {}
    }

    struct Representable: View {
        @Binding var inUpdate: Int
        @Binding var inMake: Int
        let model: Model
        let updated: (Int, Int) -> Void

        var body: Never { fatalError() }

        static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
            _makePlatformViewHost(view: view, inputs: inputs, make: { value, _, _ in
                _ = value.inMake + value.model.inMake
                return Provider()
            }, update: { _, value, _, _ in
                value.updated(value.inUpdate, value.model.inUpdate)
            })
        }

        static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs {
            _ViewListOutputs.unaryElement(view: view, inputs: inputs)
        }
    }

    struct Root: View {
        @State private var inUpdate = 0
        @State private var inMake = 0
        let model: Model
        let updated: (Int, Int) -> Void

        var body: some View {
            Representable(inUpdate: $inUpdate, inMake: $inMake, model: model, updated: updated)
            Button("Update") { inUpdate += 1 }
            Button("Make") { inMake += 1 }
        }
    }

    @Test func updatesForWhatItRead() {
        let model = Model()
        var updates: [[Int]] = []
        let host = TestHost(Root(model: model, updated: { updates.append([$0, $1]) }))
        host.flush()
        #expect(updates == [[0, 0]])
        host.tap("Update")
        #expect(updates == [[0, 0], [1, 0]])
        model.inUpdate += 1
        host.flush()
        #expect(updates == [[0, 0], [1, 0], [1, 1]])
        updates = []
        model.unread += 1
        host.flush()
        #expect(updates.isEmpty)
    }

    @Test func updatesForWhatMakeRead() {
        let model = Model()
        var updates = 0
        let host = TestHost(Root(model: model, updated: { _, _ in updates += 1 }))
        host.flush()
        host.tap("Make")
        #expect(updates == 2)
        // The update after it read neither: the binding is let go, the object still tells of its next change.
        host.tap("Make")
        #expect(updates == 2)
        model.inMake += 1
        host.flush()
        #expect(updates == 3)
        model.inMake += 1
        host.flush()
        #expect(updates == 3)
    }
}
