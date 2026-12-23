import Foundation
import Testing
@testable import SwiftUICharts

/// What a chart decides before it draws: stacks, domains, labels, colors.
@MainActor struct ChartsTests {
    private func layout<C: ChartContent>(_ axis: ChartAxisConfig = ChartAxisConfig(), @ChartContentBuilder _ content: () -> C) -> ChartLayout {
        var marks: [ChartMark] = []
        content()._marks(into: &marks)
        return ChartLayout(marks: marks, axis: axis)
    }

    @Test func barsOfOneCategoryStack() {
        let layout = layout {
            BarMark(x: .value("x", "a"), y: .value("y", 3.0)).foregroundStyle(by: .value("s", "one"))
            BarMark(x: .value("x", "a"), y: .value("y", 4.0)).foregroundStyle(by: .value("s", "two"))
            BarMark(x: .value("x", "b"), y: .value("y", -2.0)).foregroundStyle(by: .value("s", "one"))
        }
        #expect(layout.spans[0]! == (0, 3))
        #expect(layout.spans[1]! == (3, 7))
        #expect(layout.spans[2]! == (0, -2))
        #expect(layout.yDomain.lowerBound <= -2 && layout.yDomain.upperBound >= 7)
        #expect(layout.legend.map(\.series) == ["one", "two"])
    }

    @Test func positionedBarsStandSideBySide() {
        let layout = layout {
            BarMark(x: .value("x", "a"), y: .value("y", 3.0)).position(by: .value("s", "one"))
            BarMark(x: .value("x", "a"), y: .value("y", 4.0)).position(by: .value("s", "two"))
        }
        #expect(layout.spans[1]! == (0, 4))
        #expect(layout.positions == ["one", "two"])
        #expect(layout.legend.isEmpty)
    }

    @Test func aScaleWithoutZeroFitsItsLine() {
        var axis = ChartAxisConfig()
        axis.yIncludesZero = false
        let line = layout(axis) {
            LineMark(x: .value("x", 0), y: .value("y", 96.0))
            LineMark(x: .value("x", 1), y: .value("y", 99.0))
        }
        #expect(line.yDomain == 96...99)
        #expect(layout { LineMark(x: .value("x", 0), y: .value("y", 5.0)) }.yDomain.lowerBound == 0)
    }

    @Test func datesAreLabelledAtRoundTimes() throws {
        let calendar = Calendar.current
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9, minute: 7)))
        let day = ChartDateTicks(start.timeIntervalSinceReferenceDate...start.addingTimeInterval(8 * 3600).timeIntervalSinceReferenceDate, count: 4)
        #expect((2...4).contains(day.values.count))
        for value in day.values {
            let parts = calendar.dateComponents([.minute, .second], from: Date(timeIntervalSinceReferenceDate: value))
            #expect(parts.minute == 0 && parts.second == 0)
        }
        let month = ChartDateTicks(start.timeIntervalSinceReferenceDate...start.addingTimeInterval(20 * 86400).timeIntervalSinceReferenceDate, count: 5)
        #expect(month.values.allSatisfy { calendar.component(.hour, from: Date(timeIntervalSinceReferenceDate: $0)) == 0 })
    }

    @Test func aSectorKeepsItsInset() {
        let path = ChartLayout.sector(center: .zero, inner: 0, outer: 50, from: 0, to: .pi / 2, inset: 2)
        #expect(!path.isEmpty)
        #expect(path.boundingRect.minX > 0 && path.boundingRect.minY > 0)
        #expect(path.boundingRect.maxX <= 50.01)
    }

    @Test func largeNumbersAreShort() {
        #expect(ChartLayout.format(1_500_000) == "1.5M")
        #expect(ChartLayout.format(20_000) == "20K")
        #expect(ChartLayout.format(0.25) == "0.25")
        #expect(ChartLayout.format(1200) == "1200")
    }
}
