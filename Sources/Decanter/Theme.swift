import AppKit
import SwiftUI

/// Decanter's look, in the Mac's own accent colour: glassy cards that lift on hover, serif page titles and a soft glow
/// at the top of each page. Shared by every page so the app reads as one piece.
enum Theme {
    static let rose = Color(red: 1.00, green: 0.48, blue: 0.56)
    static let wine = Color(red: 0.86, green: 0.22, blue: 0.40)
    static let plum = Color(red: 0.62, green: 0.30, blue: 0.86)

    static let brand = LinearGradient(colors: [rose, wine, plum], startPoint: .leading, endPoint: .trailing)
    static let brandDiagonal = LinearGradient(colors: [rose, wine, plum], startPoint: .topLeading, endPoint: .bottomTrailing)

    /// Page titles share the wordmark's serif.
    static func pageTitle(_ size: CGFloat = 30) -> Font { .system(size: size, weight: .semibold, design: .serif) }
    static func sectionTitle() -> Font { .system(size: 19, weight: .semibold, design: .serif) }
}

/// A glassy rounded card. With `hover`, it lifts slightly and its edge picks up the brand gradient.
struct CardStyle: ViewModifier {
    var radius: CGFloat = 14
    var hover = true
    var padding: CGFloat? = nil
    @StateObject private var hovering = Box(false)

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let lifted = hover && hovering.value
        content
            .padding(padding ?? 0)
            .background {
                shape.fill(Color.primary.opacity(lifted ? 0.065 : 0.04))
                    .background(.ultraThinMaterial, in: shape)
            }
            .overlay {
                shape.strokeBorder(lifted
                    ? AnyShapeStyle(Color.accentColor.opacity(0.6))
                    : AnyShapeStyle(LinearGradient(colors: [.white.opacity(0.14), .white.opacity(0.04)],
                                                   startPoint: .top, endPoint: .bottom)),
                    lineWidth: lifted ? 1.2 : 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: lifted ? Color.accentColor.opacity(0.18) : .black.opacity(0.18), radius: lifted ? 14 : 6, y: lifted ? 6 : 2)
            .scaleEffect(lifted ? 1.012 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: lifted)
            .onHover { inside in if hover { hovering.value = inside } }
    }
}

extension View {
    func card(radius: CGFloat = 14, hover: Bool = true, padding: CGFloat? = nil) -> some View {
        modifier(CardStyle(radius: radius, hover: hover, padding: padding))
    }

    /// The soft wine glow behind a page's top edge.
    func pageGlow() -> some View {
        background(alignment: .top) {
            ZStack(alignment: .topLeading) {
                RadialGradient(colors: [Color.accentColor.opacity(0.08), .clear], center: .topLeading, startRadius: 0, endRadius: 520)
                RadialGradient(colors: [Color.primary.opacity(0.04), .clear], center: .topTrailing, startRadius: 0, endRadius: 460)
            }
            .frame(height: 420)
            .allowsHitTesting(false)
            .ignoresSafeArea()
        }
    }
}

/// A page's serif title with an optional line underneath.
struct PageHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Theme.pageTitle())
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing()
        }
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// A section heading: a short brand-gradient bar and a serif title.
struct SectionHeading: View {
    let title: String
    var body: some View {
        HStack(spacing: 8) {
            Capsule().fill(Color.accentColor).frame(width: 4, height: 18)
            Text(title).font(Theme.sectionTitle())
        }
        .accessibilityAddTraits(.isHeader)
    }
}
