import SwiftUI
import UIKit
import DayLogCore

/// Colours, fonts and shapes from the Daily Logger screen designs. Every colour has a dark-mode partner.
enum Theme {
    static let background = dynamic(light: "#F6F4EF", dark: "#121417")
    static let card = dynamic(light: "#FFFFFF", dark: "#1E2126")
    static let ink = dynamic(light: "#1B1F24", dark: "#F2F1EC")
    static let muted = dynamic(light: "#5B6068", dark: "#A3A8B0")
    static let border = dynamic(light: "#E4E0D5", dark: "#33373E")
    static let track = dynamic(light: "#E4E0D5", dark: "#33373E")
    static let chipFill = dynamic(light: "#F6F4EF", dark: "#26292F")
    static let segmentTrack = dynamic(light: "#E9E5DA", dark: "#26292F")
    static let badge = dynamic(light: "#EEE9DC", dark: "#33373E")

    /// Study blue (the default accent).
    static let accent = Color(hex: "#3340C4")
    static let accentTint = dynamic(light: "#E3E6FA", dark: "#262C5C")
    static let accentText = dynamic(light: "#2A35A8", dark: "#AEB5F5")

    /// Large titles and numbers: the designs use Space Grotesk; SF Rounded is the closest system font.
    static func display(_ style: Font.TextStyle, weight: Font.Weight = .bold) -> Font {
        .system(style, design: .rounded, weight: weight)
    }

    /// A lighter tint of a category colour for selected chips and tiles.
    static func tint(_ hex: String) -> Color {
        Color(hex: hex).opacity(0.14)
    }

    private static func dynamic(light: String, dark: String) -> Color {
        Color(UIColor { traits in
            UIColor(Color(hex: traits.userInterfaceStyle == .dark ? dark : light))
        })
    }
}

/// White rounded card with the hairline border from the designs.
struct CardBackground: ViewModifier {
    var radius: CGFloat = 20

    func body(content: Content) -> some View {
        content
            .background(Theme.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}

extension View {
    func card(radius: CGFloat = 20) -> some View { modifier(CardBackground(radius: radius)) }
}

/// Small grey section label ("What are you doing?", "Subject").
struct FieldLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Big full-width call to action ("Start timer", "Save session").
struct PrimaryButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    var foreground: Color = .white

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.display(.title3))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(color.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Flow layout for subject chips (wraps onto new lines).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Selectable pill ("Algorithms") or tile ("Lecture") in the category's colour.
struct ChoiceChip: View {
    let title: String
    var systemImage: String?
    let selected: Bool
    let color: String
    var tile = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if tile {
                    VStack(spacing: 6) {
                        if let systemImage { Image(systemName: systemImage).font(.title3) }
                        Text(title).font(.subheadline.weight(selected ? .bold : .semibold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 68)
                    .padding(.horizontal, 4)
                } else {
                    Text(title).font(.subheadline.weight(selected ? .bold : .semibold))
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                }
            }
            .foregroundStyle(selected ? Color(hex: color) : Theme.ink)
            .background(selected ? Theme.tint(color) : Theme.card,
                        in: RoundedRectangle(cornerRadius: tile ? 16 : 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: tile ? 16 : 22, style: .continuous)
                .stroke(selected ? Color(hex: color) : Theme.border, lineWidth: selected ? 2 : 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Icon for an activity name, as in the designs (falls back to the category icon).
enum ActivityIcon {
    static func name(for activity: String, fallback: String?) -> String {
        switch activity.lowercased() {
        case "lecture": return "display"
        case "self-study": return "book"
        case "test": return "checkmark.square"
        case "walk": return "figure.walk"
        case "run": return "figure.run"
        case "strength training": return "dumbbell"
        default: return fallback ?? "circle"
        }
    }
}

/// "Thursday, Dec 17"
enum DayText {
    static func header(_ instant: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(instant)).formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    static func time(_ instant: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(instant)).formatted(date: .omitted, time: .shortened)
    }

    /// "3:44 PM to 4:26 PM"
    static func range(_ session: Session, now: Int64) -> String {
        "\(time(session.startAt)) to \(session.endAt.map(time) ?? "now")"
    }
}
