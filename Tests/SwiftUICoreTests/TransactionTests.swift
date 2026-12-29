import Foundation
import Observation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

/// Each transaction's changes are an update of their own (measured against SwiftUI on iOS 27).
@MainActor @Suite struct TransactionTests {
    @Observable final class Model {
        var x = 0.0
        var y = 0.0
    }

    struct Labels: View {
        let model: Model
        var log: (String) -> Void = { _ in }
        var body: some View {
            let _ = Counter.hit("Labels")
            VStack {
                ProgressLabel(progress: model.x)
                ProgressLabel(progress: model.y)
            }
            .onChange(of: model.x) { log("x \($0) \($1)") }
            .onChange(of: model.y) { log("y \($0) \($1)") }
        }
    }

    /// The second change to a property in one turn animates, from the first.
    @Test func changeBeforeAnAnimatedOneIsAnUpdateOfItsOwn() {
        let model = Model(), host = TestHost(Labels(model: model))
        var completions = 0
        model.x = 1
        withAnimation(.linear(duration: 1)) { model.x = 2 } completion: { completions += 1 }
        host.flush()
        host.advance(by: 0.5)
        #expect(host.texts == ["p=150", "p=0"])
        #expect(completions == 0)
        host.finishAnimations()
        #expect(host.texts == ["p=200", "p=0"])
        #expect(completions == 1)
    }

    @Test func changeAfterAnAnimatedOneDoesNotAnimate() {
        let model = Model(), host = TestHost(Labels(model: model))
        withAnimation(.linear(duration: 1)) { model.x = 1 }
        model.y = 1
        host.flush()
        host.advance(by: 0.5)
        #expect(host.texts == ["p=50", "p=100"])
    }

    /// What runs goes on around a value set at once.
    @Test func plainChangeKeepsTheRunningAnimation() {
        let model = Model(), host = TestHost(Labels(model: model))
        withAnimation(.linear(duration: 1)) { model.x = 1 }
        host.flush()
        host.advance(by: 0.5)
        #expect(host.texts == ["p=50", "p=0"])
        model.x = 2
        host.flush()
        #expect(host.texts == ["p=150", "p=0"])
        host.finishAnimations()
        #expect(host.texts == ["p=200", "p=0"])
    }

    /// Two bodies, then the actions of both in order.
    @Test func actionsRunAfterTheLastUpdate() {
        var log: [String] = []
        let model = Model(), host = TestHost(Labels(model: model) { log.append($0) })
        Counter.reset()
        model.x = 1
        withAnimation(.linear(duration: 1)) { model.x = 2 }
        #expect(log.isEmpty)
        host.flush()
        #expect(log == ["x 0.0 1.0", "x 1.0 2.0"])
    }

    @Test func sameAnimationIsOneUpdate() {
        struct Screen: View {
            @State private var x = 0.0
            @State private var y = 0.0
            let show: (Binding<Double>, Binding<Double>) -> Void
            var body: some View {
                let _ = Counter.hit("Screen")
                Text("\(x) \(y)").onAppear { show($x, $y) }
            }
        }
        var (x, y): (Binding<Double>, Binding<Double>) = (.constant(0), .constant(0))
        let host = TestHost(Screen { (x, y) = ($0, $1) })
        host.flush()
        Counter.reset()
        withAnimation(.linear(duration: 1)) { x.wrappedValue = 1 }
        withAnimation(.linear(duration: 1)) { y.wrappedValue = 1 }
        host.flush()
        #expect(Counter["Screen"] == 1)
        withAnimation(.linear(duration: 2)) { x.wrappedValue = 0 }
        withAnimation(.linear(duration: 1)) { y.wrappedValue = 0 }
        host.flush()
        #expect(Counter["Screen"] == 3)
    }

    /// Several changes, one completion; an interrupted animation completes when it would have by itself.
    @Test func completionsRunOnceAndOnTime() {
        let model = Model(), host = TestHost(Labels(model: model))
        var log: [String] = []
        withAnimation(.linear(duration: 0.6)) { model.x = 1; model.y = 1 } completion: { log.append("long") }
        host.flush()
        host.advance(by: 0.2)
        withAnimation(.linear(duration: 0.3)) { model.x = 0 } completion: { log.append("short") }
        host.flush()
        host.advance(by: 0.35)
        #expect(log == ["short"])
        host.finishAnimations()
        #expect(log == ["short", "long"])
    }

    @Test func completionRunsWhenNothingChanged() async throws {
        var isDone = false
        withAnimation { } completion: { isDone = true }
        #expect(!isDone)
        for _ in 0..<100 where !isDone { try await Task.sleep(for: .milliseconds(10)) }
        #expect(isDone)
    }

    /// The hold ends on a timer, between two events: the drag starts with the next one.
    @Test func dragAfterAHoldStarts() async throws {
        var translation: CGFloat?, ended = false
        let gesture = LongPressGesture(minimumDuration: 0.05).sequenced(before: DragGesture(minimumDistance: 0)
            .onChanged { translation = $0.translation.height }
            .onEnded { _ in ended = true })
        #expect(gesture._dragDistance == nil)
        let recognizer = gesture._makeRecognizer()
        recognizer.handle(PointerEvent(phase: .began, location: .zero, timestamp: 0))
        #expect(recognizer.dragDistance == nil)
        for _ in 0..<100 where recognizer.dragDistance == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(recognizer.dragDistance == 0)
        recognizer.handle(PointerEvent(phase: .moved, location: CGPoint(x: 0, y: 5), timestamp: 0.2))
        recognizer.handle(PointerEvent(phase: .moved, location: CGPoint(x: 0, y: 45), timestamp: 0.3))
        #expect(translation == 40)
        recognizer.handle(PointerEvent(phase: .ended, location: CGPoint(x: 0, y: 45), timestamp: 0.4))
        #expect(ended)
    }
}
