import SwiftUI

/// One account in the CBAR-4 list (design §2 row anatomy). Rows never reorder; only
/// the terracotta ✓ badge and the inspection ring move. Single click INSPECTS (pure
/// view state, zero daemon traffic). In the dead state rows dim to 60%, bars go
/// greyscale, and every stamp becomes "as of Xm ago".
struct AccountRow: View {
    @ObservedObject var model: StatusModel
    let p: ProfileStatus
    let status: DaemonStatus
    let inspected: Bool
    let dead: Bool
    let frozenStamp: String? // "as of 4m ago" when dead, else nil
    /// Show the "codex" harness pill (TABS-1): true in mixed-harness contexts;
    /// false inside a harness-scoped page, where the tab already says it.
    var showHarnessTag = true
    let onInspect: () -> Void
    @State private var hovering = false
    /// Read here rather than on the model: `@AppStorage` is a `DynamicProperty`
    /// and only publishes from inside a View. One preference governs the menu
    /// bar AND these rows, because "used or left" is how the operator reads
    /// usage, not a per-surface taste.
    @AppStorage(FleetDisplay.remainingKey) private var showsRemaining = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header
            // WHICH login this profile holds (CAP-3), a dim caption indented
            // under the name — the list-row sibling of DetailCard's email line
            // (and ccu's). Only OAuth profiles carry account_email, so no
            // provider gate is needed.
            if let email = p.accountEmail {
                HStack(spacing: 0) {
                    Text(email)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        // Selectable because the detail card, which used to be the
                        // one place you could select it from, no longer repeats it.
                        .textSelection(.enabled)
                    // Codex: when the paid period ends, from the login's own
                    // id_token (the daemon drops a date already past).
                    if let until = Self.planUntilLabel(
                        p.codexPlanUntil, estimated: p.codexPlanUntilEstimated, now: Date())
                    {
                        Text(" · \(until)").lineLimit(1).fixedSize()
                    }
                }
                .font(Theme.fine)
                .foregroundStyle(.secondary)
                .padding(.leading, 22)
                .padding(.top, -3)
            }
            // Codex profiles publish `provider == "openai"` but carry %-windows
            // (INT-2), so they take a bar path, not the third-party availability
            // line — but their window SET is dynamic (weekly-only since 2026-07,
            // OpenAI dropped the 5h limit), so codex rows render whatever windows
            // exist instead of assuming the claude {5h, 7d} pair.
            if p.provider != "anthropic" && !p.isCodex {
                thirdPartyLine
            } else if p.isCodex {
                codexRows
            } else if p.weeklyHero {
                weeklyHeroRows
            } else {
                fiveHourRow
                secondaryRow()
            }
            if let busy = resetBusyText {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(busy).font(Theme.sub).foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            } else if let confirm {
                inlineConfirm(confirm)
            }
        }
        .animation(.easeOut(duration: 0.18), value: confirm)
        .padding(.vertical, 8).padding(.horizontal, 12)
        .background(
            // Inspected owns the 0.08 fill + ring; a bare hover gets a lighter 0.045
            // wash — a quieter cousin of ActionRow's 0.08 hover — so rows read as
            // clickable without masquerading as inspected.
            RoundedRectangle(cornerRadius: 11)
                .fill(Color.primary.opacity(inspected ? 0.08 : (hovering ? 0.045 : 0)))
                .overlay(
                    // An armed confirm outlines the row in the action's hue: this
                    // is the account the buttons below act on.
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(
                            confirm.map { $0.tint.opacity(0.7) }
                                ?? Color.primary.opacity(inspected ? 0.18 : 0),
                            lineWidth: 1)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onInspect)
        .onHover { hovering = $0 }
        .contextMenu { AccountContextMenu(model: model, p: p, status: status) }
        .opacity(dead ? 0.6 : 1)
        .help(
            "\(p.name) · \(p.tier ?? p.provider)"
                + (p.accountEmail.map { " · \($0)" } ?? "")
                + " — click to inspect"
        )
        // An armed confirm's buttons must stay reachable on their own.
        .accessibilityElement(children: confirm == nil ? .combine : .contain)
        .accessibilityLabel(voiceOver)
    }

    // MARK: - Inline confirm (delete / choose + use a reset / remove from chain)

    private var confirm: RowConfirm? { RowConfirm.armed(for: p.name, in: model) }

    /// This row's running reset spawn, worded for its step: the listing
    /// spends nothing, the spend does.
    private var resetBusyText: String? {
        if model.resetInFlight == p.name { return "Using a usage-limit reset…" }
        if model.resetListInFlight == p.name { return "Reading usage-limit resets…" }
        return nil
    }

    @ViewBuilder
    private func inlineConfirm(_ confirm: RowConfirm) -> some View {
        switch confirm {
        case .delete(let prompt):
            // `confirmDelete`'s login guard, made visible: a login can hold it
            // for its whole browser wait, and a dead button must look dead.
            InlineConfirm(
                message: prompt, action: "Delete", tint: confirm.tint,
                disabled: model.loginInFlight != nil,
                onCancel: { model.cancelDelete() }, onConfirm: { model.confirmDelete() })
        case .reset(let prompt):
            InlineConfirm(
                message: prompt, action: "Use reset", tint: confirm.tint,
                disabled: model.useResetBlocked,
                onCancel: { model.cancelReset() }, onConfirm: { model.confirmReset() })
        case .chooseReset(let choices):
            InlineChooser(
                message: choices.prompt,
                choices: choices.offers.map { ($0.id, StatusModel.resetOfferLine($0)) },
                tint: confirm.tint,
                onCancel: { model.cancelReset() }, onChoose: { model.chooseReset($0) })
        case .remove(let prompt):
            InlineConfirm(
                message: prompt, action: "Remove", tint: confirm.tint,
                onCancel: { model.cancelRemoval() }, onConfirm: { model.confirmRemoval() })
        }
    }

    // MARK: - Header (badge + name + tier + badge cluster)

    private var header: some View {
        HStack(spacing: 7) {
            // Active mark wears the harness's identity hue (TABS-1.1):
            // terracotta = claude, royal blue = codex.
            Image(systemName: p.active ? "checkmark.circle.fill" : "circle")
                .font(Theme.mark)
                .foregroundStyle(p.active ? (p.isCodex ? Theme.codex : Theme.accent) : Color.secondary)
            // A spent account's name mutes — a pre-attentive "this one's unavailable".
            Text(p.name).font(Theme.title).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(rowSpentTag != nil ? Color.secondary : Color.primary)
            if let tier = p.tier {
                Text(tier).font(Theme.meta).foregroundStyle(.secondary).lineLimit(1)
            } else if p.provider != "anthropic" {
                Text(providerLabel).font(Theme.meta).foregroundStyle(.secondary)
            }
            // INT-2: a small "codex" harness tag so a user seeing TWO checkmarked rows
            // (one claude-active, one codex-active) reads them as two independent slots,
            // not a duplicate-active bug. Mirrors the tier/provider caption's altitude.
            // Hidden inside harness-scoped pages (TABS-1 — the tab already scopes it).
            if p.isCodex && showHarnessTag {
                Text("codex")
                    .font(Theme.badge)
                    .padding(.vertical, 1).padding(.horizontal, 6)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Spacer(minLength: 4)
            // The badges keep their intrinsic width (higher layout priority); a long
            // name is the sole truncation sink, so a wide cluster never clips to
            // "watchi…" on the fixed 340pt panel.
            badgeCluster.layoutPriority(1)
        }
    }

    /// The spent badge to show in THIS row — suppressed on frozen data (`dead`) so a
    /// stale 100% can't assert "spent" while the rotation engine already treats the
    /// window as reset. `ProfileStatus.spentTag` stays the pure "at cap on last read".
    private var rowSpentTag: String? { dead ? nil : p.spentTag }

    @ViewBuilder private var badgeCluster: some View {
        HStack(spacing: 6) {
            // A dead login gets a WORDED danger pill, not an icon-only glyph: its
            // fetches surface as RateLimited/Cached (the 429 mask), and an icon
            // beside a "RateLimited" text lost that fight — the operator read the
            // text and chased a rate limit while the real fix was a re-login
            // (observed 2026-07-12).
            if p.authBroken {
                Label("login expired", systemImage: "exclamationmark.shield.fill")
                    .font(Theme.badge).fixedSize()
                    .padding(.vertical, 1).padding(.horizontal, 6)
                    .background(Theme.danger.opacity(0.18), in: Capsule())
                    .foregroundStyle(Theme.danger)
                    .help("Login expired — clauth login \(p.name)")
            }
            // Exhausted: a 5h or weekly window is at its cap → the account can't be
            // used until it resets. A danger pill naming the spent window (§5 danger).
            if let tag = rowSpentTag {
                Text(tag)
                    .font(Theme.badge).fixedSize()
                    .padding(.vertical, 1).padding(.horizontal, 6)
                    .background(Theme.danger.opacity(0.18), in: Capsule())
                    .foregroundStyle(Theme.danger)
                    .help("This account has hit a usage limit — unavailable until it resets")
            }
            // FLEET-1: banked reset credits, on EVERY codex row that has one —
            // not only beside a spent window, where the Codex page used to be
            // the single surface. A banked reset is an ASSET you can spend to
            // reopen a window early, so it changes which account you pick
            // BEFORE anything is spent; hiding it until the limit lands is
            // showing it exactly when it is too late to plan around. Neutral
            // (codex teal, not danger) for the same reason: nothing is wrong.
            if let banked = CodexStrip.bankedCount(p) {
                // A FILLED badge, the same weight as the danger pills above,
                // not a bare glyph and a digit: the first cut was tinted teal
                // text on a dark card and read as decoration you scan past
                // (AX, 2026-09-09). The word is in it too — "1" beside a
                // circular-arrow glyph is a puzzle, "1 reset" is a fact.
                Label(
                    banked == 1
                        ? String(localized: "1 reset")
                        : String(localized: "\(banked) resets"),
                    systemImage: "arrow.counterclockwise"
                )
                .font(Theme.badge).fixedSize()
                .padding(.vertical, 1).padding(.horizontal, 6)
                .background(Theme.codex.opacity(0.22), in: Capsule())
                .foregroundStyle(Theme.codex)
                .help(banked == 1
                    ? "1 free rate-limit reset banked on this account — right-click → Use a usage-limit reset… to spend it"
                    : "\(banked) free rate-limit resets banked on this account — right-click → Use a usage-limit reset… to spend one")
            }
            // "watching" (not a bare bolt): auto-switch is watching this account and
            // will rotate away from it at its threshold (sapphire = the armed hue, §5).
            if p.fallback?.armed == true {
                Label("watching", systemImage: "bolt.fill")
                    .font(Theme.badge).foregroundStyle(Theme.sapphire).fixedSize()
                    .help("Auto-switch is watching this account — it rotates away at the threshold")
            }
            if p.fallback?.lastResort == true {
                Image(systemName: "flag.fill").font(Theme.badge).foregroundStyle(.secondary)
                    .help(ChainEdit.lastResortLegend)
            }
            if p.hasLiveSession {
                Text("in use").font(Theme.badge).foregroundStyle(.secondary)
                    .help("A claude session is attached to this account")
            }
            // Suppressed while the login is broken: the stale fetch status is a
            // CONSEQUENCE of the dead login (its 429/cached reads), and showing
            // both makes the transient-looking one win attention.
            if !p.authBroken, p.isStale, let fs = p.fetchStatus {
                Text(fs).font(Theme.badge).foregroundStyle(Theme.warning)
            }
        }
    }

    // MARK: - Hero row (the big bar: claude's 5h; codex's hero window)

    private var fiveHourRow: some View { heroRow("5h", p.fiveHour, tick: p.fallback?.threshold) }

    private func heroRow(_ label: String, _ w: UsageWindow?, tick: Double?) -> some View {
        let pct = w?.utilizationPct ?? 0
        return VStack(spacing: 4) {
            UsageBar(
                pct: pct,
                color: dead ? Color.secondary.opacity(0.5) : Theme.usageColor(pct, threshold: tick ?? 100),
                height: 7,
                threshold: tick,
                remaining: showsRemaining
            )
            HStack {
                Text(label).font(Theme.fine).foregroundStyle(.tertiary)
                UsageFigure(pct: pct, remaining: showsRemaining)
                Spacer()
                Text(stamp(w?.resetsAt)).font(Theme.meta).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Codex rows (dynamic window set — weekly-only since 2026-07)

    /// The hero bar is the short (5h) window when present, else the weekly —
    /// labeled truthfully, so a weekly-only account shows ONE "7d" bar with its
    /// real multi-day reset instead of a phantom 5h row and a dashed 7d. The
    /// secondary mini-row appears only when both windows exist.
    ///
    /// The tick marks where auto-switch LEAVES, so on a codex row it belongs on the
    /// weekly bar and nowhere else: the codex walk rotates on the chain-wide weekly
    /// line, and the per-member `threshold` the daemon publishes for a codex member
    /// is the walk's default constant — identical for every member and read by
    /// nothing. Drawing it on a 5h bar would mark a line codex never acts on.
    @ViewBuilder private var codexRows: some View {
        if let hero = p.heroWindow {
            let heroIsFiveHour = p.fiveHour != nil
            // Only a chain member is watched at all; a non-member gets no line.
            let weeklyTick = p.fallback == nil ? nil : status.weeklyLine(for: .codex)
            heroRow(heroIsFiveHour ? "5h" : "7d", hero,
                    tick: heroIsFiveHour ? nil : weeklyTick)
            if heroIsFiveHour, p.sevenDay != nil {
                secondaryRow(weeklyTick: weeklyTick)
            }
        } else {
            Text("No usage data yet").font(Theme.meta).foregroundStyle(.tertiary)
        }
    }

    // MARK: - Claude without a 5h limit (the top plan since 2026-11)

    /// The weekly window is the hero, exactly as on a weekly-only codex row: ONE
    /// "7d" bar with its multi-day reset, ticked where auto-switch leaves — this
    /// member's weekly line, the only line the walk still judges it on. The
    /// per-model windows keep their mini bar below (Fable alone, since the 7d it
    /// used to sit beside is now the hero and carries the shared reset).
    @ViewBuilder private var weeklyHeroRows: some View {
        if let weekly = p.sevenDay {
            heroRow("7d", weekly,
                    tick: p.fallback == nil ? nil : status.memberWeeklyLine(p))
            if let fable = p.fableWeek {
                miniBar("Fb", fable.utilizationPct)
            }
        } else {
            Text("No usage data yet").font(Theme.meta).foregroundStyle(.tertiary)
        }
    }

    // MARK: - 7d / Fable secondary row (half-width bars + shared weekly reset)

    /// `weeklyTick` marks the codex rotation line on the 7d mini bar when the hero is
    /// a 5h window; claude rows pass nil, because their line is the 5h one the hero
    /// already carries.
    private func secondaryRow(weeklyTick: Double? = nil) -> some View {
        HStack(spacing: 12) {
            miniBar("7d", p.sevenDay?.utilizationPct, tick: weeklyTick)
            // Fable is a limited-trial window — render it only while the daemon still
            // reports it. The trial window simply drops out of status.json when it
            // ends, so `fableWeek` goes nil (no hardcoded end date), and the row
            // collapses to 7d + the weekly reset without a dangling "Fb —".
            if let fable = p.fableWeek {
                miniBar("Fb", fable.utilizationPct)
            }
            // A SINGLE weekly reset countdown (7d and Fable share the weekly
            // boundary), right-aligned to mirror the 5h row's "resets in …".
            if let stamp = weeklyResetStamp {
                Text(stamp).font(Theme.meta).foregroundStyle(.secondary).fixedSize()
            }
        }
    }

    /// The shared weekly reset, suppressed when the data is frozen — the 5h line
    /// already carries the "as of Xm ago" stamp, and a frozen countdown would read as
    /// live. Prefers the 7d window's reset, falling back to Fable's (they share the
    /// weekly boundary) so a row never loses the timer if only one window carries it.
    private var weeklyResetStamp: String? {
        dead ? nil : Theme.resetHint(p.sevenDay?.resetsAt ?? p.fableWeek?.resetsAt)
    }

    private func miniBar(_ label: String, _ pct: Double?, tick: Double? = nil) -> some View {
        HStack(spacing: 6) {
            Text(label).font(Theme.fine).foregroundStyle(.tertiary)
            UsageBar(
                pct: pct ?? 0,
                color: dead ? Color.secondary.opacity(0.5)
                            : Theme.usageColor(pct ?? 0, threshold: tick ?? 100),
                height: 5,
                threshold: tick,
                remaining: showsRemaining
            )
            .frame(maxWidth: .infinity)
            UsageFigure(
                pct: pct,
                remaining: showsRemaining,
                font: Theme.meta.monospacedDigit(),
                color: .secondary,
                wordsAxis: false
            )
            .fixedSize()
        }
    }

    // MARK: - Third-party line (never %-bars)

    private var thirdPartyLine: some View {
        let available = p.thirdParty?.available
        let (text, color): (String, Color) = {
            switch available {
            case .some(true): return ("Available", Theme.success)
            case .some(false): return ("Unavailable", Theme.danger)
            case .none: return ("No data yet", .secondary)
            }
        }()
        return HStack(spacing: 7) {
            Circle().fill(dead ? Color.secondary : color).frame(width: 8, height: 8)
            Text(text).font(Theme.meta).foregroundStyle(.secondary)
            if let checked = stampChecked(p.fetchedAt) {
                Text("· \(checked)").font(Theme.meta).foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Helpers

    // clauth emits the provider's own display name (`anthropic` for OAuth, else a
    // recognised third-party provider's name), so we surface it verbatim.
    private var providerLabel: String { p.provider }

    private func stamp(_ iso: String?) -> String {
        if let frozenStamp { return frozenStamp }
        return Theme.resetHint(iso) ?? "—"
    }

    private func stampChecked(_ iso: String?) -> String? {
        if let frozenStamp { return frozenStamp }
        guard let iso, let d = Theme.parseISO(iso) else { return nil }
        return "checked \(StatusModel.ago(Int(Date().timeIntervalSince(d))))"
    }

    private var voiceOver: String {
        var parts = [p.name]
        // INT-2: name the harness so assistive tech hears the two-slots distinction
        // the visual "codex" tag conveys.
        if p.isCodex { parts.append("codex") }
        if p.active { parts.append("active account") }
        if let tier = p.tier { parts.append(tier) }
        // Parity with the hover tooltip: WHICH account this profile holds is
        // CAP-3's whole point — assistive tech must hear it too.
        if let email = p.accountEmail { parts.append(email) }
        // Order mirrors the visual badge cluster: spent pill, then the watching chip.
        if let tag = rowSpentTag { parts.append("\(tag) — hit a usage limit") }
        if p.fallback?.armed == true { parts.append("armed, watching") }
        // Codex windows are dynamic (weekly-only since 2026-07) — read the hero
        // window so VoiceOver names a real number, never a phantom 5h zero.
        if p.weeklyHero {
            if let weekly = p.sevenDay {
                parts.append("weekly \(FleetDisplay.shown(weekly.utilizationPct, remaining: showsRemaining)) percent \(axisWord)")
            }
        } else if p.provider == "anthropic" {
            parts.append("session \(FleetDisplay.shown(p.fiveHourPct, remaining: showsRemaining)) percent \(axisWord)")
        } else if p.isCodex, let hero = p.heroWindow {
            let name = p.fiveHour != nil ? "session" : "weekly"
            parts.append("\(name) \(FleetDisplay.shown(hero.utilizationPct, remaining: showsRemaining)) percent \(axisWord)")
        }
        return parts.joined(separator: ", ")
    }

    /// The word VoiceOver uses for the axis currently on screen. Reading "used"
    /// while the row prints what is left would be worse than saying nothing.
    private var axisWord: String { FleetDisplay.axisWord(remaining: showsRemaining) }
}


extension AccountRow {
    /// "until Oct 21" for a plan end ahead of `now` — "until ~Oct 21" when the
    /// daemon estimated it (rolled a stale period forward) — the year only when
    /// it is not `now`'s; nil for nil, an unparseable stamp, or a date already
    /// past (the daemon filters those too; this keeps a stale file honest).
    /// Pure so it is unit-tested.
    nonisolated static func planUntilLabel(
        _ iso: String?, estimated: Bool = false, now: Date
    ) -> String? {
        guard let iso, let date = Theme.parseISO(iso), date > now else { return nil }
        let cal = Calendar.current
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: now)
        let style = sameYear
            ? Date.FormatStyle().month(.abbreviated).day()
            : Date.FormatStyle().month(.abbreviated).day().year()
        return "until \(estimated ? "~" : "")\(date.formatted(style))"
    }
}
