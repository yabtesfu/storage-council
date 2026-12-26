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

    /// Red only for high, so that it always means stop and look. There is no
    /// green, which could be taken for "safe to delete".
    var color: Color { self == .high ? .red : .secondary }

    /// The level's part of the summary bar, from strong to faint.
    var barStyle: AnyShapeStyle {
        switch self {
        case .high: AnyShapeStyle(.red)
        case .medium: AnyShapeStyle(Color.primary.opacity(0.55))
        case .low: AnyShapeStyle(Color.primary.opacity(0.32))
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
                .transformEnvironment(\.font) { if prominent { $0 = .headline } }
                .background {
                    Capsule()
                        .fill(risk.color.opacity(highlighted ? 0.25 : 0))
                        .padding(.horizontal, -6)
                        .padding(.vertical, -2)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(risk.accessibilityName)
                .transition(.opacity)
            } else {
                // Most rows have no verdict; a dash keeps the ones that do easy to find.
                Text(verbatim: "–")
                    .foregroundStyle(.tertiary)
                    .help("Not judged: no built-in rule covers this item.")
                    .accessibilityLabel("Not judged")
            }
        }
        // Under Reduce Motion nothing animates: a changed label also changes
        // the badge's width, which would move it.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: risk)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: highlighted)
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

/// A stacked bar of high, medium and low impact sizes. It covers the listed
/// items only, which are the category's largest; the table's header says so.
struct RiskSummaryBar: View {
    let summary: RiskSummary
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
                            .fill(style(of: segment.risk))
                            .frame(width: max(width(of: segment.bytes, in: proxy.size.width), 3))
                    }
                }
                .frame(width: proxy.size.width, alignment: .leading)
            }
            .frame(height: 6)
            // One line at any width, so the rows below never move. Without
            // room for the sizes it shows the names only, never a cut size.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { legend(sizes: true) }
                HStack(spacing: 8) { legend(sizes: true) }
                HStack(spacing: 14) { legend(sizes: false) }
            }
            .lineLimit(1)
            .help(description)
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Removal risk of the listed items")
        .accessibilityValue(description)
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: summary)
    }

    private func legend(sizes: Bool) -> some View {
        ForEach(segments.filter { $0.bytes > 0 }, id: \.risk) { segment in
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(style(of: segment.risk))
                    .frame(width: 8, height: 8)
                Text(sizes ? "\(title(of: segment.risk)) \(formatted(segment.bytes))" : title(of: segment.risk))
            }
        }
    }

    private func style(of risk: AdviceRisk?) -> AnyShapeStyle {
        risk?.barStyle ?? AnyShapeStyle(Color.primary.opacity(0.12))
    }

    private func width(of bytes: Int64, in total: CGFloat) -> CGFloat {
        let gaps = CGFloat(max(segments.filter { $0.bytes > 0 }.count - 1, 0)) * 2
        return (total - gaps) * CGFloat(bytes) / CGFloat(max(summary.total, 1))
    }

    private func title(of risk: AdviceRisk?) -> String { risk?.title ?? "Not judged" }

    private var description: String {
        segments.filter { $0.bytes > 0 }.map { segment in
            "\(title(of: segment.risk)) \(formatted(segment.bytes))"
        }.joined(separator: ", ")
    }
}
