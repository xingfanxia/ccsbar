import SwiftUI

/// The panel's top-level pages (TABS-1, codexbar-style): a cross-harness glance
/// page plus one management page per harness. Tabs exist only for harnesses clauth
/// actually supports — no dead chrome for providers it can't switch.
enum ProviderTab: String, CaseIterable, Sendable {
    case overview, claude, codex, gemini

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        }
    }

    /// SF Symbol per tab — native glyphs, not brand bitmaps (license-clean and
    /// they template-render correctly in both appearances).
    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .claude: return "sparkle"
        case .codex: return "hexagon"
        case .gemini: return "sparkle"
        }
    }

    /// Only daemon-backed pages have a Harness. Gemini uses the agy CLI.
    var harness: Harness? {
        switch self {
        case .overview, .gemini: return nil
        case .claude: return .claude
        case .codex: return .codex
        }
    }

    /// The tab's identity hue (TABS-1.1, codexbar-style provider colors):
    /// claude terracotta, codex blue (#0A60FF, sampled from codexbar itself);
    /// Overview is cross-harness, so it stays neutral.
    var tint: Color? {
        switch self {
        case .overview: return nil
        case .claude: return Theme.accent
        case .codex: return Theme.codex
        case .gemini: return Theme.gemini
        }
    }

    /// The SELECTED tab's solid pill fill — PER-PROVIDER, from codexbar's brand
    /// color map: codex #49A3B0, claude terracotta (the darkened `actVerb`
    /// variant so the white label stays AA — white on raw terracotta is under
    /// 4.5:1). Overview has no provider → neutral wash + primary label.
    /// Only codex is blue; claude is orange — never the other way around.
    var pillFill: Color? {
        switch self {
        case .overview: return nil
        case .claude: return Theme.actVerb
        case .codex: return Theme.codex
        case .gemini: return Theme.gemini
        }
    }

    /// UserDefaults key for the persisted selection (read/written by StatusModel —
    /// NOT @AppStorage: a DynamicProperty inside an ObservableObject never
    /// publishes, so the model persists manually and publishes via @Published).
    static let persistenceKey = "providerTab"
}

/// The codexbar-style top tab bar: four equal segments (glyph + label), the
/// selected one filled in the accent wash, and — the signature detail — a small
/// usage-colored underline bar per harness tab showing that harness's ACTIVE
/// account 5h burn, so "which agent is near its limit" is answered without
/// entering the tab. Overview carries no underline (nothing to summarize into 3pt).
struct ProviderTabBar: View {
    @ObservedObject var model: StatusModel
    /// The underline is a bar with no number beside it, so it is the one
    /// surface that cannot self-correct a wrong axis — and it sat directly
    /// above rows reading the other way, filling by spend while they counted
    /// down. Same trap the menu-bar label fell into ("a bar filled 94% by
    /// spend beside the number 6 left"), one view further out.
    @AppStorage(FleetDisplay.remainingKey) private var showsRemaining = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(ProviderTab.allCases.enumerated()), id: \.element) { i, tab in
                segment(tab, index: i)
            }
        }
        .padding(.horizontal, 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Provider pages")
    }

    private func segment(_ tab: ProviderTab, index: Int) -> some View {
        let selected = model.tab == tab
        return Button {
            model.tab = tab
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    // Brand glyphs for the harness tabs (template-tinted white
                    // on the selected pill), SF grid for Overview — codexbar's
                    // anatomy.
                    ProviderGlyphView(tab: tab)
                    Text(tab.title).font(Theme.sub).fontWeight(selected ? .semibold : .regular)
                }
                underline(for: tab, selected: selected)
            }
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(TabSegmentStyle(selected: selected, pillFill: tab.pillFill))
        // ⌘1–⌘4 jump straight to a page.
        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        .accessibilityLabel("\(tab.title) tab")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// The 3pt usage underline: the harness's active-account 5h % in the shared
    /// usage color ramp. Hidden (clear, height-preserving) when the tab has no
    /// harness or the harness has no active account — labels stay vertically
    /// aligned across segments. Decorative: the rows/detail read the real numbers.
    @ViewBuilder private func underline(for tab: ProviderTab, selected: Bool) -> some View {
        // The hero window (5h when it exists, else weekly — codex is weekly-only
        // as of 2026-07), so the underline never goes blank just because a
        // provider dropped its short window. On the SELECTED pill the usage-color
        // ramp is illegible against the solid brand fill, so the bar switches to
        // white-on-translucent-white there (length still carries the number);
        // hidden only on tabs with no active account.
        let active = tab.harness.flatMap { model.activeProfile(for: $0) }
        let pct = tab == .gemini
            ? model.agy.activeUsage?.fiveHour ?? model.agy.activeUsage?.weekly
            : active?.heroWindow?.utilizationPct
        UsageBar(
            pct: pct ?? 0,
            color: selected
                ? .white
                : (pct.map { Theme.usageColor($0, threshold: active?.fallback?.threshold ?? 100) } ?? .clear),
            height: 4,
            track: selected ? Color.white.opacity(0.3) : Theme.track,
            remaining: showsRemaining
        )
        .frame(width: 67)
        .opacity(pct == nil ? 0 : 1)
        .accessibilityHidden(true)
    }
}

/// Selected = a solid provider-brand pill with a white label (Overview:
/// neutral wash + primary label); unselected = secondary label with the
/// panel's quiet hover treatment (AccountRow's 0.045 idiom).
private struct TabSegmentStyle: ButtonStyle {
    let selected: Bool
    let pillFill: Color?
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(
                selected ? (pillFill == nil ? Color.primary : .white) : Color.secondary)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? (pillFill ?? Color.primary.opacity(0.12))
                          : (hovering ? Color.primary.opacity(0.045) : .clear))
            )
            .onHover { hovering = $0 }
    }
}
