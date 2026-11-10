import SwiftUI

/// The Overview page (TABS-1, codexbar-style): one glance card per harness —
/// glyph + harness name, the active account's identity (name, email, tier), the
/// updated stamp, and 5h/7d mini bars. Read-only + navigation: tapping a card
/// jumps to that harness's management page. No chain editing, no switch verbs —
/// those live on the per-harness pages.
struct OverviewPage: View {
    @ObservedObject var model: StatusModel
    let status: DaemonStatus
    let dead: Bool

    var body: some View {
        VStack(spacing: 7) {
            ForEach(Harness.allCases, id: \.self) { harness in
                HarnessCard(model: model, harness: harness, dead: dead)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 7)
        .opacity(dead ? 0.6 : 1)
    }
}

/// One harness's glance card. Empty harness → an invitation, not a blank: the
/// card names the setup path and still navigates to the page that has the door.
private struct HarnessCard: View {
    @ObservedObject var model: StatusModel
    let harness: Harness
    let dead: Bool
    @State private var hovering = false
    /// The same one preference the account rows and the menu bar read — the
    /// Overview's bars are the same figures, so they cannot read the other way.
    @AppStorage(FleetDisplay.remainingKey) private var showsRemaining = false

    private var tab: ProviderTab { harness == .codex ? .codex : .claude }
    private var active: ProfileStatus? { model.activeProfile(for: harness) }
    private var count: Int { model.profiles(for: harness).count }

    var body: some View {
        Button { model.tab = tab } label: {
            VStack(alignment: .leading, spacing: 7) {
                header
                if let active {
                    identityLine(active)
                    bars(active)
                } else if count > 0 {
                    Text("No active account — pick one on the \(tab.title) page.")
                        .font(Theme.fine).foregroundStyle(.secondary)
                } else {
                    Text(harness == .codex
                         ? "No codex accounts yet — set up in the Codex tab."
                         : "No Claude accounts yet — set up in the Claude tab.")
                        .font(Theme.fine).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 10).padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11)
                    .fill(Color.primary.opacity(hovering ? 0.06 : 0.035))
            )
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open the \(tab.title) page")
        .accessibilityLabel(voiceOver)
    }

    private var header: some View {
        HStack(spacing: 7) {
            // The provider's BRAND glyph (TABS-1.2, from codexbar's icon set),
            // tinted with the harness identity hue.
            ProviderGlyphView(tab: tab, size: 13)
                .foregroundStyle(tab.tint ?? Theme.accent)
            Text(tab.title).font(Theme.body).fontWeight(.semibold)
            if let tier = active?.tier {
                Text(tier).font(Theme.sub).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text(dead ? "as of \(model.frozenAge)" : "updated \(model.freshAge) ago")
                .font(Theme.fine).foregroundStyle(.tertiary)
            Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.tertiary)
        }
    }

    private func identityLine(_ active: ProfileStatus) -> some View {
        HStack(spacing: 6) {
            Text(active.name).font(Theme.meta).fontWeight(.medium)
            if let email = active.accountEmail {
                Text(email).font(Theme.fine).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
    }

    /// Only the windows that exist (codex is weekly-only since 2026-07 — a
    /// dashed phantom "5h —" bar would mislead more than a single honest 7d).
    private func bars(_ active: ProfileStatus) -> some View {
        HStack(spacing: 12) {
            if let five = active.fiveHour {
                miniBar("5h", five.utilizationPct, threshold: active.fallback?.threshold)
            }
            if let seven = active.sevenDay {
                miniBar("7d", seven.utilizationPct, threshold: nil)
            }
            if active.fiveHour == nil, active.sevenDay == nil {
                Text("No usage data yet").font(Theme.fine).foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
        }
    }

    private func miniBar(_ label: String, _ pct: Double?, threshold: Double?) -> some View {
        HStack(spacing: 6) {
            Text(label).font(Theme.fine).foregroundStyle(.tertiary)
            UsageBar(
                pct: pct ?? 0,
                color: dead ? Color.secondary.opacity(0.5)
                            : Theme.usageColor(pct ?? 0, threshold: threshold ?? 100),
                height: 5,
                remaining: showsRemaining
            )
            .frame(maxWidth: .infinity)
            UsageFigure(
                pct: pct,
                remaining: showsRemaining,
                font: Theme.fine.monospacedDigit(),
                color: .secondary
            )
            .fixedSize()
        }
    }

    private var voiceOver: String {
        var parts = [tab.title]
        if let active {
            parts.append("active \(active.name)")
            if let email = active.accountEmail { parts.append(email) }
            // The hero window, named truthfully: a weekly-only account (codex,
            // or a Claude plan with no 5h limit) must not read "session 0".
            if let hero = active.heroWindow {
                parts.append(
                    "\(active.fiveHour != nil ? "session" : "weekly") "
                        + "\(FleetDisplay.shown(hero.utilizationPct, remaining: showsRemaining))"
                        + " percent \(FleetDisplay.axisWord(remaining: showsRemaining))"
                )
            }
        } else {
            parts.append(count > 0 ? "no active account" : "no accounts yet")
        }
        parts.append("opens the \(tab.title) page")
        return parts.joined(separator: ", ")
    }
}
