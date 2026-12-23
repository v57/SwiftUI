import Foundation
import Observation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

@Observable
@MainActor
private final class Alerts { var pending: String?; var route = "cameras"; var names = ["Front", "Back"] }

/// A page opened by a task of the view it replaces: a notification that opens one camera of a page of cameras.
@MainActor
@Suite(.serialized)
struct TaskSwitchTests {
    private struct Page: View {
        let alerts: Alerts
        @State var pushed: String?

        var body: some View {
            let names = alerts.names
            Group {
                if let route = pushed {
                    VStack {
                        Text("Camera \(route)")
                        Button("Back") { pushed = nil }
                    }
                    .id(route)
                } else {
                    VStack { ForEach(names, id: \.self) { name in Button(name) { pushed = name } } }
                        .navigationDestination(item: .constant(String?.none)) { Text($0) }
                }
            }
            .task(id: [alerts.pending ?? "", names.joined()]) {
                guard let open = alerts.pending, names.contains(open) else { return }
                alerts.pending = nil
                pushed = open
            }
            .task(id: names) {}
        }
    }

    private struct Root: View {
        let alerts: Alerts
        var body: some View {
            Group {
                switch alerts.route {
                case "cameras": Page(alerts: alerts)
                default: Text("Other")
                }
            }
            .overlay { if alerts.route == "none" { Text("Away") } }
        }
    }

    @Test func aTaskOpensAPageInPlaceOfItsOwn() async throws {
        let alerts = Alerts()
        let host = TestHost(Root(alerts: alerts))
        for _ in 0..<3 {
            #expect(host.view(withText: "Front") != nil)
            alerts.pending = "Front"
            alerts.route = "cameras"
            for _ in 0..<20 { host.flush(); try await Task.sleep(for: .milliseconds(5)) }
            #expect(alerts.pending == nil)
            #expect(host.view(withText: "Camera Front") != nil)
            host.tap("Back")
            for _ in 0..<5 { host.flush(); try await Task.sleep(for: .milliseconds(5)) }
            // The grid's own buttons still open one.
            host.tap("Front")
            #expect(host.view(withText: "Camera Front") != nil)
            host.tap("Back")
        }
    }
}
