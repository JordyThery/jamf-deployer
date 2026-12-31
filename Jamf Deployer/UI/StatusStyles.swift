import SwiftUI
import JTKit

/// Tells VoiceOver about a result or error that otherwise only shows on screen.
func announce(_ message: String) {
    AccessibilityNotification.Announcement(message).post()
}

extension View {
    /// One VoiceOver stop for a status row, name first: "Permissions,
    /// Failed. Missing Read Policies." instead of three stops, status first.
    func statusRowAccessibility(title: String, status: StatusIndicator, detail: String) -> some View {
        statusRowAccessibility(title: title, status: status.spokenLabel, detail: detail)
    }

    func statusRowAccessibility(title: String, status: String, detail: String) -> some View {
        // all in the label: macOS doesn't expose a grouped element's value to
        // every client, and VoiceOver reads the same words either way
        accessibilityElement(children: .ignore)
            .accessibilityLabel(detail.isEmpty ? "\(title), \(status)" : "\(title), \(status). \(detail)")
    }
}

extension StatusIndicator {
    /// The same words as the icon's own accessibility label.
    var spokenLabel: String {
        switch self {
        case .success: "Passed"
        case .failure: "Failed"
        case .warning: "Needs attention"
        case .neutral: "Not applicable"
        case .running: "In progress"
        }
    }
}

/// A status or warning line whose symbol carries the color while the text
/// keeps the readable label color, as JTKit's `StatusIndicator` does.
/// System orange, yellow and green text fall well below the 4.5:1 contrast
/// small text needs on a light background.
struct TintedIconLabelStyle: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title
        } icon: {
            configuration.icon
                .foregroundStyle(tint)
        }
    }
}

extension LabelStyle where Self == TintedIconLabelStyle {
    /// Colors only the symbol: `Label(…).labelStyle(.tintedIcon(.orange))`.
    static func tintedIcon(_ tint: Color) -> TintedIconLabelStyle {
        TintedIconLabelStyle(tint: tint)
    }
}

extension View {
    /// The label of a small icon-only button: at least the 20 by 20 points
    /// the Human Interface Guidelines ask of a control on the Mac, clickable
    /// all over instead of only on the symbol.
    func smallIconHitArea() -> some View {
        frame(minWidth: 20, minHeight: 20)
            .contentShape(Rectangle())
    }
}

/// One side of a field change: "− before" or "+ after", in the readable
/// label color on a light red or green wash, so the text keeps its contrast
/// and the sign, not only the color, says which side it is.
struct DiffLine: View {
    enum Side {
        case before
        case after
    }

    let side: Side
    let text: String

    init(_ side: Side, _ text: String) {
        self.side = side
        self.text = text
    }

    var body: some View {
        Text("\(side == .before ? "−" : "+") \(text)")
            .font(.caption.monospaced())
            .padding(.horizontal, 3)
            .background((side == .before ? Color.red : Color.green).opacity(0.15),
                        in: RoundedRectangle(cornerRadius: 3))
            .accessibilityLabel("\(side == .before ? "Before" : "After"): \(text)")
    }
}
