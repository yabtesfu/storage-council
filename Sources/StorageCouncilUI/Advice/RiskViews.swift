import SwiftUI

extension AdviceRisk {
    var title: String {
        switch self {
        case .high: "High"
        case .medium: "Medium"
        case .low: "Low impact"
        }
    }

    /// What the level means, as the advisor guide defines it.
    var meaning: String {
        switch self {
        case .high: "May hold data that exists nowhere else, or an app or macOS stops working without it."
        case .medium: "An app must rebuild or download it again, or a setting or session is lost."
        case .low: "Recreated automatically at little cost."
        }
    }

    /// A different shape per level, so the levels differ without color.
    var symbolName: String {
        switch self {
        case .high: "exclamationmark.octagon.fill"
        case .medium: "exclamationmark.triangle.fill"
        case .low: "arrow.triangle.2.circlepath.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .high: .red
        case .medium: .orange
        case .low: .green
        }
    }

    var accessibilityName: String {
        switch self {
        case .high: "High risk if removed"
        case .medium: "Medium risk if removed"
        case .low: "Low impact if removed"
        }
    }
}

extension AdviceRecovery {
    var title: String {
        switch self {
        case .recreatedAutomatically: "Recreated automatically when needed"
        case .downloadable: "Can be downloaded again"
        case .rebuildable: "Can be rebuilt from other files"
        case .notRecoverable: "Nothing recreates it. It may exist nowhere else."
        }
    }
}

/// A risk level as glyph and label. `highlighted` flashes it briefly when a
/// provider's answer arrives.
struct RiskBadge: View {
    let risk: AdviceRisk?
    var highlighted = false
    var prominent = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let risk {
                Label {
                    Text(risk.title)
                } icon: {
                    Image(systemName: risk.symbolName)
                        .foregroundStyle(risk.color)
                }
                // Only the prominent badge sets a font; others inherit the caller's.
                .transformEnvironment(\.font) { if prominent { $0 = .title3.weight(.semibold) } }
                .padding(.horizontal, prominent ? 10 : 4)
                .padding(.vertical, prominent ? 5 : 1)
                .background(Capsule().fill(risk.color.opacity(highlighted ? 0.3 : prominent ? 0.14 : 0)))
                .scaleEffect(highlighted && !reduceMotion ? 1.06 : 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(risk.accessibilityName)
                .transition(.opacity)
            } else {
                Text("Not judged")
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("Not judged")
            }
        }
        // Under Reduce Motion nothing animates: a changed label also changes
        // the badge's width, which would move it.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: risk)
        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.3), value: highlighted)
    }
}

/// Sizes of the listed items by risk, for one category.
public struct RiskSummary: Equatable, Sendable {
    public var bytes: [AdviceRisk: Int64] = [:]
    public var notJudged: Int64 = 0

    public init() {}

    public var total: Int64 { bytes.values.reduce(notJudged, +) }
    public var isEmpty: Bool { total == 0 }
    public var hasJudgedItems: Bool { bytes.values.contains { $0 > 0 } }
}

/// A stacked bar of high, medium and low impact sizes. It grows into place
/// when it first appears, unless Reduce Motion is on.
struct RiskSummaryBar: View {
    let summary: RiskSummary
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var segments: [(risk: AdviceRisk?, bytes: Int64)] {
        AdviceRisk.allCases.reversed().map { ($0, summary.bytes[$0] ?? 0) } + [(nil, summary.notJudged)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(segments.filter { $0.bytes > 0 }, id: \.risk) { segment in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(segment.risk?.color ?? Color.secondary.opacity(0.35))
                            .frame(width: max(width(of: segment.bytes, in: proxy.size.width), 3))
                    }
                }
                .frame(width: proxy.size.width, alignment: .leading)
                .scaleEffect(x: grown ? 1 : 0.02, anchor: .leading)
            }
            .frame(height: 8)
            HStack(spacing: 14) {
                ForEach(segments.filter { $0.bytes > 0 }, id: \.risk) { segment in
                    HStack(spacing: 4) {
                        if let risk = segment.risk {
                            Image(systemName: risk.symbolName).foregroundStyle(risk.color)
                            Text("\(risk.title) \(formatted(segment.bytes))")
                        } else {
                            Image(systemName: "circle.dashed").foregroundStyle(.secondary)
                            Text("Not judged \(formatted(segment.bytes))")
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Removal risk of the listed items")
        .accessibilityValue(accessibilityValue)
        .onAppear {
            guard !grown else { return }
            if reduceMotion {
                grown = true
            } else {
                withAnimation(.spring(duration: 0.7, bounce: 0.15).delay(0.1)) { grown = true }
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: summary)
    }

    private func width(of bytes: Int64, in total: CGFloat) -> CGFloat {
        let gaps = CGFloat(max(segments.filter { $0.bytes > 0 }.count - 1, 0)) * 2
        return (total - gaps) * CGFloat(bytes) / CGFloat(max(summary.total, 1))
    }

    private var accessibilityValue: String {
        segments.filter { $0.bytes > 0 }.map { segment in
            "\(segment.risk?.title ?? "Not judged") \(formatted(segment.bytes))"
        }.joined(separator: ", ")
    }
}
