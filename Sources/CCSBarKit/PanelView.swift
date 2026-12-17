import AppKit
import SwiftUI

/// The menu-bar dropdown, hosted in `MenuBarExtra(.window)`. Since TABS-1 the
/// panel is a tab ROUTER (codexbar-style): global banners → the provider tab bar
/// (Overview / Claude / Codex / Gemini) → the selected page → the shared actions rows.
/// The per-harness pages keep the CBAR-4 "Preflight" anatomy (design §2): strip →
/// account LIST (inspect-first) → detail card → chain rail → config disclosure.
/// Gemini uses the clauth CLI independently of the daemon and its socket.
struct PanelView: View {
    /// The menu-bar figure knobs (FLEET-1). `@AppStorage` in a View, never in
    /// an `ObservableObject` — see `FleetDisplay`.
    @AppStorage(FleetDisplay.barsKey) private var fleetShowsBars = false
    @AppStorage(FleetDisplay.remainingKey) private var fleetShowsRemaining = false
    @AppStorage(FleetDisplay.activeOnlyKey) private var fleetShowsActiveOnly = false
    @AppStorage(FleetDisplay.disarmedKey) private var fleetShowsDisarmed = true
    @ObservedObject var model: StatusModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            switch model.tab {
            case .overview:
                daemonPage { status, dead in OverviewPage(model: model, status: status, dead: dead) }
            case .claude:
                daemonPage(claudePage)
            case .codex:
                daemonPage(codexPage)
            case .gemini:
                GeminiPage(model: model)
                footer(dead: false)
            }
        }
        .frame(width: 420)
        .padding(.vertical, 14)
        // Report the content's own height, never the window's: the anchor
        // sizes the window FROM this, so it must not be stretched by it.
        .fixedSize(horizontal: false, vertical: true)
        .background {
            if !model.isPreview {
                GeometryReader { geo in PanelTopAnchor(contentHeight: geo.size.height) }
            }
        }
        .onAppear { if !model.isPreview { model.resetInspection() } }
    }

    // MARK: - Populated panel: banners → tab bar → page → actions

    @ViewBuilder
    private var header: some View {
        // Global banners: model-wide states that must be visible from ANY page —
        // a rejected config edit or a finished command's notice, an in-flight
        // login, and the rename/add editors (TextFields need a stable focus
        // home). Confirms are not here: each opens inside the row that asked
        // for it (`InlineConfirm`).
        if let error = model.lastCommandError {
            commandErrorBanner(error)
        }
        if let notice = model.lastCommandNotice {
            commandNoticeBanner(notice)
        }
        if let flight = model.loginInFlight {
            LoginFlightBanner(flight: flight)
        }
        if let name = model.renaming {
            RenameBanner(model: model, name: name)
        }
        if let harness = model.addingHarness {
            AddAccountBanner(model: model, harness: harness)
        }
        if let name = model.settingSetupToken {
            SetupTokenBanner(model: model, name: name)
        }
        ProviderTabBar(model: model)
        Divider().padding(.horizontal, 14).padding(.top, 7)
    }

    @ViewBuilder
    private func daemonPage<Content: View>(_ page: (DaemonStatus, Bool) -> Content) -> some View {
        switch model.liveness {
        case .outOfDate(let schema):
            outOfDateState(schema)
        case .down:
            emptyState
        case .ok, .stalled:
            if let status = model.status {
                page(status, model.liveness.isStalled)
                if let skew = model.versionSkew {
                    Text("daemon clauth \(skew); ccsbar targets \(StatusModel.expectedClauthVersion)")
                        .font(Theme.micro).foregroundStyle(.secondary)
                        .padding(.horizontal, 19).padding(.top, 7)
                }
                footer(dead: model.liveness.isStalled)
            } else {
                emptyState
            }
        }
    }

    @ViewBuilder
    private func footer(dead: Bool) -> some View {
        Divider().padding(.horizontal, 14).padding(.vertical, 10)
        actions(dead: dead)
    }

    // MARK: - Claude page (the pre-TABS-1 panel body, harness-scoped)

    @ViewBuilder
    private func claudePage(_ status: DaemonStatus, dead: Bool) -> some View {
        // Machine-wide Claude Code token usage (TOK-4) — ambient context ABOVE the
        // per-account strip. tokens.json is CLAUDE CODE telemetry, so the strip
        // lives on this page, not Overview. Present only when a snapshot exists
        // (startExpanded pins the hover-only detail open for headless snapshot
        // media, which can't hover).
        if model.machineTokens != nil {
            TokensStrip(model: model, startExpanded: model.isPreview)
            Divider().padding(.horizontal, 14)
        }
        StatusStrip(model: model)
        Divider().padding(.horizontal, 14)
        harnessBody(status, harness: .claude, dead: dead)
    }

    // MARK: - Codex page (TABS-1)

    @ViewBuilder
    private func codexPage(_ status: DaemonStatus, dead: Bool) -> some View {
        CodexStrip(model: model)
        // PROXY-1: local-file/state row — independent of daemon liveness, so
        // it renders (and works) even on a dead-daemon page.
        CodexProxyRow().padding(.horizontal, 10)
        Divider().padding(.horizontal, 14)
        harnessBody(status, harness: .codex, dead: dead)
    }

    /// The shared page body below the strip: accounts → detail → chain → config.
    /// With ZERO profiles on this harness, the accounts section's first-run door
    /// owns the whole page — a chain rail pointing at an empty Configure would be
    /// a dead-end hint, so it (and the disclosure) render only once accounts exist.
    @ViewBuilder
    private func harnessBody(_ status: DaemonStatus, harness: Harness, dead: Bool) -> some View {
        AccountsSection(model: model, status: status, harness: harness, dead: dead)
        // The card draws its OWN divider, and only when it has something the
        // row above does not already say — a rule over an empty region reads as
        // a section that failed to load.
        if let inspected = model.inspected, inspected.harnessKind == harness {
            DetailCard(model: model, p: inspected, dead: dead)
        }
        if !model.profiles(for: harness).isEmpty {
            Divider().padding(.horizontal, 14).padding(.vertical, 10)
            ChainRail(model: model, status: status, harness: harness, dead: dead)
            if model.showConfig {
                ConfigView(model: model, status: status, harness: harness)
                    .padding(.horizontal, 19).padding(.top, 7)
            }
        }
    }

    // MARK: - Actions (§2 — 24pt rows, shared across pages)

    private func actions(dead: Bool) -> some View {
        VStack(spacing: 1) {
            ActionRow(icon: "arrow.clockwise", title: "Refresh usage") {
                if model.tab == .gemini {
                    model.readAgy(inspect: model.agy.inspected)
                } else {
                    model.refresh()
                    if model.tab == .overview, !model.agy.loading {
                        model.readAgy(mode: .menu(activeOnly: fleetShowsActiveOnly))
                    }
                }
            }
            .disabled(dead || (model.tab == .gemini && (model.agy.loading || model.agy.switching)))
            .keyboardShortcut("r", modifiers: [])
            // The options grid. Two to a row, leading checkboxes.
            //
            // They were four full-width switch rows whose labels all began
            // "Menu bar shows…" — one sentence with the last word changed, long
            // to read and hard to tell apart. Two-up fixed the height and AX
            // still did not like it (「感觉不好看」), for a structural reason: a
            // switch needs a right edge to sit against, so with two per row the
            // first column's switch lands in the MIDDLE of the row, a saturated
            // slab with the next label starting a few points after it.
            //
            // A checkbox leads instead of trails, so both columns start at the
            // same two x positions and the labels' ragged ends fall where
            // nothing has to line up. Dropping the per-option glyphs is part of
            // it: an icon column here competed with the checkbox column for the
            // same job. Icons now mean "this row does something when you press
            // it" — Refresh and Quit — and their absence means "this sets
            // something". The copy and the order live in `PanelDisplayOption`.
            Text("OPTIONS")
                .font(Theme.sectionLabel).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(PanelDisplayOption.allCases) { option in
                    PanelCheckToggle(isOn: binding(for: option)) {
                        Text(option.label).font(Theme.sub).lineLimit(1)
                    }
                    .help(option.help)
                }
                // Start at login sits in the same grid rather than in a row of
                // its own: it is not a display preference, but it IS the same
                // kind of thing — a switch you set once — and a lone full-width
                // row under a two-up grid is the ragged edge the grid exists to
                // avoid. The section is called OPTIONS for that reason.
                if LoginItem.isAvailable {
                    PanelCheckToggle(isOn: Binding(
                        get: { LoginItem.isEnabled },
                        set: { LoginItem.setEnabled($0) }
                    )) {
                        Text("Start at login").font(Theme.sub).lineLimit(1)
                    }
                    .help("Open ccsbar when you log in. The clauth daemon starts separately, through its own LaunchAgent.")
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 8)
            let quit = model.tab == .gemini ? "Quit ccsbar" : "Quit ccsbar · daemon keeps running"
            ActionRow(icon: "power", title: quit) { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
                .help(model.tab == .gemini ? "Quit ccsbar" : "The clauth daemon keeps running — auto-switch continues.")
        }
        .padding(.horizontal, 10)
    }

    /// `@AppStorage` needs a compile-time key per property, so the four
    /// preferences stay declared above and the list maps onto them here.
    private func binding(for option: PanelDisplayOption) -> Binding<Bool> {
        switch option {
        case .disarmed: return $fleetShowsDisarmed
        case .activeOnly: return $fleetShowsActiveOnly
        case .remaining: return $fleetShowsRemaining
        case .bars: return $fleetShowsBars
        }
    }

    // MARK: - Command notice banner (the error banner's neutral twin)

    private func commandNoticeBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            Text(message).font(Theme.fine).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Theme.success.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 14).padding(.bottom, 7)
    }

    // MARK: - Config-command error banner (TECH-11)

    private func commandErrorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.danger)
            Text(message).font(Theme.fine).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Theme.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 14).padding(.bottom, 7)
    }

    // MARK: - Empty / out-of-date states

    private func outOfDateState(_ schema: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("ccsbar out of date", systemImage: "arrow.up.circle")
                .font(Theme.sub).foregroundStyle(Theme.warning)
            Text("The daemon writes status.json schema \(schema); this ccsbar reads up to \(supportedSchema). Update ccsbar.")
                .font(Theme.fine).foregroundStyle(.secondary)
            Divider().padding(.vertical, 7)
            ActionRow(icon: "power", title: "Quit ccsbar") { NSApp.terminate(nil) }
        }
        .padding(.horizontal, 19).padding(.top, 10)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("clauth daemon not running", systemImage: "moon.zzz")
                .font(Theme.sub).foregroundStyle(.secondary)
            Text("Start it with `clauth daemon` (or the LaunchAgent), then reopen.")
                .font(Theme.fine).foregroundStyle(.tertiary)
            Divider().padding(.vertical, 7)
            ActionRow(icon: "power", title: "Quit ccsbar") { NSApp.terminate(nil) }
        }
        .padding(.horizontal, 19).padding(.top, 10)
    }
}

// MARK: - Action row

/// A full-width action row: SF Symbol + title, with a hover highlight.
struct ActionRow: View {
    let icon: String
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 19)
                Text(title).font(Theme.body).lineLimit(1)
                Spacer()
            }
            .padding(.vertical, 6).padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .background(hovering ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
