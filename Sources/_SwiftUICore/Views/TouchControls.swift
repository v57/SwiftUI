#if os(iOS)
import Foundation
import CoreGraphics

// The stock controls as iOS draws them. Sizes measured from SwiftUI's on iOS 26.

/// A control's label: a second text under the first is a smaller, secondary one.
struct _TouchLabel<Content: View>: View {
    let content: Content
    var body: some View {
        Group(subviews: content) { subviews in
            if subviews.count > 1 {
                VStack(alignment: .leading) {
                    subviews[0]
                    // A subview keeps the environment it was written in, so the style goes around the content.
                    Group(subviews: content.font(.subheadline).foregroundStyle(.secondary)) { ForEach($0.dropFirst()) { $0 } }
                }
            } else {
                subviews
            }
        }
    }
}

// MARK: - Stepper

public struct ResolvedStepper: Equatable, Sendable {
    public var isEnabled: Bool
    public var canIncrement: Bool
    public var canDecrement: Bool
}

/// UIKit's stepper.
struct _StepperControl: View {
    let canIncrement: @MainActor () -> Bool
    let canDecrement: @MainActor () -> Bool
    let increment: (@MainActor () -> Void)?
    let decrement: (@MainActor () -> Void)?
    var body: Never { primitiveBody(Self.self) }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "Stepper")
        let environment = inputs.environment
        let content = makeObservedAttribute(inputs.subgraph, of: RenderContent.self, isEqual: { $0 == $1 }) {
            let control = view.attribute.value
            return .stepper(ResolvedStepper(isEnabled: environment.value.isEnabled, canIncrement: control.canIncrement(), canDecrement: control.canDecrement()))
        }
        let viewAttribute = view.attribute
        var actions = RenderActions()
        actions.setDouble = { [weak viewAttribute] change in
            guard let viewAttribute else { return }
            let control = AnyAttribute.withoutDependencies { viewAttribute.value }
            if change > 0 { control.increment?() } else { control.decrement?() }
        }
        inputs.makePlatformNode(content: content, actions: actions)
        let tracer = inputs.tracer, path = inputs.path
        return _ViewOutputs(layout: inputs.makeLayoutAttribute { FixedLayoutComputer(size: CGSize(width: 93, height: 32), path: path, tracer: tracer) })
    }
}

// MARK: - Toggle buttons

/// `toggleStyle(.button)`: words in the accent colour, over a wash of it while on.
struct _TouchToggleButton<Label: View>: View {
    let isOn: Binding<Bool>
    let label: Label
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\._isInBar) private var isInBar
    @Environment(\.buttonStyle) private var style
    @Environment(\.tint) private var tint

    var body: some View {
        if isInBar {
            Button { isOn.wrappedValue.toggle() } label: { label }
                .environment(\._toggleButtonIsOn, isOn.wrappedValue)
        } else { onPage }
    }

    @ViewBuilder private var onPage: some View {
        let isOn = self.isOn
        Button { isOn.wrappedValue.toggle() } label: {
            label
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .contentShape(Capsule())
        }
        .environment(\.buttonStyle, .borderless)
        .background {
            let isBordered = style == .bordered || style == .borderedProminent
            if isOn.wrappedValue, isEnabled || !isBordered {
                Capsule().fill(.tint).opacity(isBordered && tint != nil ? 0.25 : 0.18)
            } else if isBordered {
                Capsule().fill(Color.touchPlatter)
            }
        }
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }
}

// MARK: - Progress

/// UIKit's activity indicator.
struct _ActivityIndicator: View {
    var body: Never { primitiveBody(Self.self) }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "ActivityIndicator")
        let environment = inputs.environment
        let size = Attribute<CGFloat>(inputs.subgraph, isEqual: { $0 == $1 }) {
            switch environment.value.controlSize {
            case .mini, .small: 14
            case .large, .extraLarge: 37
            default: 20
            }
        }
        let content = makeObservedAttribute(inputs.subgraph, of: RenderContent.self, isEqual: { $0 == $1 }) {
            .activityIndicator(size.value, environment.value.tint?.resolve(in: environment.value))
        }
        inputs.makePlatformNode(content: content, actions: nil)
        let tracer = inputs.tracer, path = inputs.path
        return _ViewOutputs(layout: inputs.makeLayoutAttribute { FixedLayoutComputer(size: CGSize(width: size.value, height: size.value), path: path, tracer: tracer) })
    }
}

struct _TouchProgressView: View {
    let configuration: ProgressViewStyleConfiguration
    let circular: Bool

    var body: some View {
        if let fraction = configuration.fractionCompleted, !circular {
            VStack(alignment: .leading, spacing: 4) {
                if let label = configuration.label { label }
                _TouchBar(fraction: fraction)
                if let value = configuration.currentValueLabel { value.font(.caption).foregroundStyle(.secondary) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue("\(Int((min(max(fraction, 0), 1) * 100).rounded()))%")
        } else {
            VStack(spacing: configuration.label == nil ? 0 : 6.44) {
                if let fraction = configuration.fractionCompleted { _CircularProgress(fraction: fraction, size: 20) } else { _ActivityIndicator() }
                if let label = configuration.label { label.foregroundStyle(.secondary) }
            }
        }
    }
}

struct _TouchBar: View {
    let fraction: Double
    var height: CGFloat = 4
    var track = Color.controlTrack
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(.tint).frame(width: proxy.size.width * CGFloat(min(max(fraction, 0), 1)))
            }
        }
        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, minHeight: height, maxHeight: height)
    }
}

extension Color {
    /// Under a bordered button (`secondarySystemFill`)
    static let touchPlatter = dynamic(rgb(0.471, 0.471, 0.502, 0.16), rgb(0.471, 0.471, 0.502, 0.32))
    static let controlTrack = dynamic(rgb(0.471, 0.471, 0.502, 0.16), rgb(0.471, 0.471, 0.502, 0.36))
    static let segmentTrack = dynamic(rgb(0.463, 0.463, 0.502, 0.12), rgb(0.463, 0.463, 0.502, 0.24))
    static let segmentSelection = dynamic(rgb(1, 1, 1), rgb(0.357, 0.357, 0.373))
    static let disabledLabel = dynamic(rgb(0.235, 0.235, 0.263, 0.3), rgb(0.922, 0.922, 0.961, 0.3))
    static let groupBox = dynamic(rgb(0.949, 0.949, 0.969), rgb(0.11, 0.11, 0.118))
}

// MARK: - Picker

/// The choice in words with arrows beside it, tinted alone and gray in a list.
struct _TouchPickerLabel<Choice: View>: View {
    let choice: Choice
    @Environment(\.isInForm) private var isInForm
    @Environment(\.menuIndicatorVisibility) private var indicator

    var body: some View {
        HStack(spacing: 4) {
            choice.lineLimit(isInForm ? nil : 1)
            if indicator != .hidden { Image(systemName: "chevron.up.chevron.down").font(.system(size: 13, weight: .medium)).imageScale(.medium) }
        }
        .padding(.horizontal, isInForm ? 0 : 12)
        .padding(.vertical, isInForm ? 0 : 7)
    }
}

/// `pickerStyle(.segmented)`: the chosen segment is a pill that slides along the track.
struct _TouchSegment: ViewModifier {
    let isSelected: Bool
    let select: @MainActor () -> Void
    let selection: Namespace.ID

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 27)
            .background {
                if isSelected {
                    Capsule().fill(Color.segmentSelection).shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                        .matchedGeometryEffect(id: 0, in: selection)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { select() } }
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// `pickerStyle(.inline)`: a row for each choice, the chosen one checked.
struct _TouchInlineOption: ViewModifier {
    let isSelected: Bool
    let select: @MainActor () -> Void
    @Environment(\.isInForm) private var isInForm

    func body(content: Content) -> some View {
        Button(action: select) {
            HStack {
                content.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(.tint).opacity(isSelected ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .environment(\._fillsRow, true)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// `pickerStyle(.wheel)`: the choices on a drum, the one in the middle chosen.
struct _TouchWheel<Options: View>: View {
    let options: Options
    let selection: SelectionContext
    @State private var position: AnyHashable?
    static var rowHeight: CGFloat { 32 }

    var body: some View {
        Group(subviews: options.font(.system(size: 21)).lineLimit(1)) { subviews in
            let rows = subviews.map { (tag: $0.element.traits.value(TagTraitKey.self) ?? AnyHashable($0.id), view: $0) }
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(rows, id: \.tag) { row in
                            row.view
                                .frame(maxWidth: .infinity)
                                .frame(height: Self.rowHeight)
                                .visualEffect { content, geometry in
                                    let frame = geometry.frame(in: .scrollView)
                                    let turn = max(-1, min(1, (frame.midY - 108) / 108))
                                    // The one in the middle stands out; the others fade as they turn away.
                                    let away = min(1, abs(frame.midY - 108) / Self.rowHeight)
                                    return content.scaleEffect(x: 1 - abs(turn) * 0.1, y: max(0.05, cos(turn * .pi / 2.2))).opacity(1 - Double(away) * 0.55 - Double(abs(turn)) * 0.25).offset(y: -turn * abs(turn) * 22)
                                }
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, (216 - Self.rowHeight) / 2)
                }
                .scrollTargetBehavior(.viewAligned)
                .onScrollGeometryChange(for: Int.self, of: { Int(($0.contentOffset.y / Self.rowHeight).rounded()) }) { _, index in
                    guard rows.indices.contains(index), rows[index].tag != position else { return }
                    position = rows[index].tag
                    selection.select(position)
                }
                .onAppear {
                    guard let chosen = rows.first(where: { selection.isSelected($0.tag) }) else { return }
                    position = chosen.tag
                    proxy.scrollTo(chosen.tag, anchor: .center)
                }
            }
        }
        .frame(height: 216)
        // Lower, it shows less of the drum.
        .frame(minHeight: 0, idealHeight: 216, maxHeight: 216)
        .mask {
            VStack(spacing: 0) {
                LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom).frame(height: 34)
                Color.black
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.7)], startPoint: .top, endPoint: .bottom).frame(height: 34)
            }
        }
        .background { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.segmentTrack.opacity(0.7)).frame(height: 32).padding(.horizontal, 9) }
        .clipped()
        .sensoryFeedback(.selection, trigger: position)
    }
}

/// `pickerStyle(.navigationLink)`: the choices on a screen of their own.
struct _TouchPickerScreen<Options: View>: View {
    let title: String
    let options: Options
    let selection: SelectionContext
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        // Choosing one goes back.
        List {
            _OptionRows(content: options, isSelected: selection.isSelected) {
                selection.select($0)
                dismiss()
            }
        }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Group box, disclosure

struct _TouchGroupBox: View {
    let configuration: GroupBoxStyleConfiguration
    var body: some View {
        VStack(alignment: .leading) {
            configuration.label.font(.headline)
            VStack { configuration.content }.frame(maxWidth: .infinity)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.groupBox))
    }
}

struct _TouchDisclosureGroup: View {
    let configuration: DisclosureGroupStyleConfiguration
    var body: some View {
        let expanded = configuration.$isExpanded
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { expanded.wrappedValue.toggle() }
            } label: {
                HStack {
                    configuration.label.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.tint)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if configuration.isExpanded { configuration.content }
        }
    }
}

// MARK: - Control groups

/// The controls share one capsule.
struct _TouchControlGroup: View {
    let content: ControlGroupStyleConfiguration.Content
    var body: some View {
        _EqualWidths { content }
            .buttonStyle(_ControlGroupButtonStyle())
            .labelStyle(.iconOnly)
            .font(.system(size: 13))
            .frame(height: 31)
            .background(Capsule().fill(Color.segmentTrack))
    }
}

private struct _ControlGroupButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .imageScale(.large)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.4 : 1)
    }
}

private struct _EqualWidths: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let ideal = (sizes.map(\.width).max() ?? 0) * CGFloat(subviews.count)
        return CGSize(width: max(ideal, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width / CGFloat(max(1, subviews.count))
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + width * (CGFloat(index) + 0.5), y: bounds.midY), anchor: .center, proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

// MARK: - Gauges

/// An open ring with a dot at the value, the label in its gap.
struct _TouchRingGauge: View {
    let configuration: GaugeStyleConfiguration
    @Environment(\.tint) private var tint

    var body: some View {
        let value = max(0, min(1, configuration.value))
        // With the ends' values under it the ring opens wider.
        let ends = configuration.minimumValueLabel != nil || configuration.maximumValueLabel != nil ? 0.035 : 0
        let ring = tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(HierarchicalShapeStyle.primary)
        ZStack {
            // The ring breaks around the dot.
            Circle().trim(from: ends, to: max(ends, 0.75 * value - 0.036)).stroke(ring, style: StrokeStyle(lineWidth: 5.5, lineCap: .round)).rotationEffect(.degrees(135))
            Circle().trim(from: min(0.75 - ends, 0.75 * value + 0.036), to: 0.75 - ends).stroke(ring, style: StrokeStyle(lineWidth: 5.5, lineCap: .round)).rotationEffect(.degrees(135))
            Circle().fill(ring).frame(width: 5.5, height: 5.5).offset(x: 26.25).rotationEffect(.degrees(135 + 270 * value))
            configuration.currentValueLabel?.font(.system(size: 24, weight: .medium)).minimumScaleFactor(0.4).lineLimit(1).frame(width: 38)
            VStack {
                Spacer(minLength: 0)
                if configuration.minimumValueLabel != nil || configuration.maximumValueLabel != nil {
                    HStack(spacing: 0) { configuration.minimumValueLabel.frame(width: 28); configuration.maximumValueLabel.frame(width: 28) }.font(.system(size: 12, weight: .medium)).lineLimit(1)
                } else {
                    configuration.label.font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
            }
        }
        .frame(width: 52.5, height: 52.5)
        .frame(width: 58, height: 58)
    }
}

/// `.accessoryLinear`: a dot on a bar.
struct _TouchLineGauge: View {
    let configuration: GaugeStyleConfiguration
    @Environment(\.tint) private var tint

    var body: some View {
        let value = CGFloat(max(0, min(1, configuration.value)))
        let fill = tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(HierarchicalShapeStyle.primary)
        HStack(spacing: 8) {
            if let leading = configuration.minimumValueLabel ?? configuration.currentValueLabel { leading.fontWeight(.semibold) }
            GeometryReader { proxy in
                let x = 4 + (proxy.size.width - 8) * value
                Capsule().fill(fill).frame(width: max(0, x - 6.5)).frame(maxHeight: .infinity)
                Capsule().fill(fill).frame(width: max(0, proxy.size.width - x - 6.5)).frame(maxHeight: .infinity).offset(x: x + 6.5)
                Circle().fill(fill).frame(width: 8, height: 8).offset(x: x - 4)
            }
            .frame(height: 8)
            if let trailing = configuration.maximumValueLabel { trailing.fontWeight(.semibold) }
        }
    }
}

struct _TouchBarGauge: View {
    let configuration: GaugeStyleConfiguration
    var body: some View {
        VStack {
            configuration.label
            HStack(spacing: 8) {
                if let minimum = configuration.minimumValueLabel { minimum }
                _TouchBar(fraction: configuration.value, height: 16, track: .segmentTrack)
                if let maximum = configuration.maximumValueLabel { maximum }
            }
            if let current = configuration.currentValueLabel { current }
        }
    }
}
#endif
