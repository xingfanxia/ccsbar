import SwiftUI

/// The canonical chain editor (design §7 — the inline Configure disclosure), upgraded
/// to Relay's hit-target standard: 28pt rows, 13pt labels, 22×22pt glyphs inside 28pt
/// targets, 10pt chevrons. The threshold menus carry a one-line legend so a number is
/// never misread as "switch TO here"; the wrap-off setting is an outcome-language
/// radio ("Stay on last account" / "Switch everything off") — the "wrap-off" jargon
/// is retired from all UI copy. All strings + presets come from `ChainEdit`.
///
/// Every control drives a daemon socket command through `StatusModel`, which surfaces
/// a pending shimmer while in flight and reverts loudly on a rejection (TECH-11).
struct ConfigView: View {
    @ObservedObject var model: StatusModel
    let status: DaemonStatus
    /// Which harness's chain this editor edits (TABS-1). Rows and the chain are
    /// filtered to it; the weekly line + wrap-off radio render for `.claude` only —
    /// codex has no wrap-off, and the weekly knob (shared daemon-side) is edited
    /// from the Claude page so ONE surface owns it.
    var harness: Harness = .claude

    private let rowHeight: CGFloat = 28
    private var chain: [String] { status.chain(for: harness) }

    var body: some View {
        DisclosureGroup(isExpanded: $model.showConfig) {
            VStack(alignment: .leading, spacing: 10) {
                // Every control here needs a running daemon (socket-only commands).
                // With the daemon down, disable + dim them and say why — a silent
                // no-op is worse than a visibly-inert control (TECH-11).
                let reachable = model.daemonReachable
                if !reachable {
                    Label("Daemon not running — controls disabled", systemImage: "bolt.slash")
                        .font(Theme.sub).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 5) {
                    // An armed-member removal asked for HERE confirms under its row
                    // (`pendingRemovalFromChain`); one asked for from the account's
                    // context menu confirms in that account row instead.
                    //
                    // Rows follow CHAIN order (unlike the main ACCOUNTS list, which is
                    // fixed file order): this is the chain editor, so Move up/down must
                    // visibly reorder the rows. The order animates on `fallbackChain`.
                    ForEach(orderedConfigProfiles) { p in
                        row(for: p)
                        if model.pendingRemovalFromChain, model.pendingRemoval == p.name,
                           let prompt = model.pendingRemovalPrompt
                        {
                            InlineConfirm(
                                message: prompt, action: "Remove", tint: Theme.warning,
                                onCancel: { model.cancelRemoval() },
                                onConfirm: { model.confirmRemoval() }
                            )
                            .padding(.bottom, 4)
                        }
                    }
                    legends
                    if harness == .claude {
                        Divider().padding(.vertical, 5)
                        weeklyRow
                        Divider().padding(.vertical, 5)
                        wrapOffRadio
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: chain)
                .disabled(!reachable)
                .opacity(reachable ? 1 : 0.45)
            }
            .padding(.top, 10)
        } label: {
            HStack(spacing: 7) {
                Label("Configure", systemImage: "slider.horizontal.3")
                    .font(Theme.body).fontWeight(.semibold)
                if model.configBusy {
                    ProgressView().controlSize(.small)
                    Text("Applying…").font(Theme.sub).foregroundStyle(.secondary)
                }
            }
        }
        .tint(Theme.accent)
    }

    /// This harness's profiles: chain members first (in chain order), then
    /// non-members — see `ChainEdit`.
    private var orderedConfigProfiles: [ProfileStatus] {
        ChainEdit.chainOrdered(status.profiles.filter { $0.harnessKind == harness }, chain: chain)
    }

    // MARK: - Per-account row (28pt hit-target standard)

    @ViewBuilder
    private func row(for p: ProfileStatus) -> some View {
        HStack(spacing: 10) {
            Text(p.name)
                .font(Theme.body).lineLimit(1).truncationMode(.tail)
                .frame(width: 101, alignment: .leading)

            if let fb = p.fallback {
                // A codex member carries no per-member threshold and no last-resort
                // mark — clauth refuses both on one, because the codex walk gives
                // every member the chain-wide weekly line. The chip STATES that line
                // where the claude menu sits, so the row reads as governed rather
                // than as missing its controls.
                if !ChainEdit.offersPerMemberKnobs(isCodex: p.isCodex) {
                    inertLineChip(status.weeklyLine(for: .codex), legend: ChainEdit.codexMemberLegend)
                } else if !ChainEdit.offersFiveHourThreshold(p) {
                    // A claude plan with no 5h limit: the 5h threshold is read by
                    // nothing, so the row states the weekly line that governs it.
                    // Its last-resort flag (below) and the context menu's weekly
                    // override and gates are still live.
                    inertLineChip(status.memberWeeklyLine(p), legend: ChainEdit.noFiveHourMemberLegend)
                } else if model.thresholdEdit == .fiveHour(p.name) {
                    customThresholdField(
                        valid: ChainEdit.parseFiveHourThreshold(model.thresholdDraft) != nil,
                        help: "0–100, whole percent"
                    )
                } else if model.thresholdEdit == .memberWeekly(p.name) {
                    // WKO: the member's own weekly line, typed via the context
                    // menu's "Weekly limit here → Custom…" (same inline field).
                    customThresholdField(
                        valid: ChainEdit.parseMemberWeekly(model.thresholdDraft) != nil,
                        help: "0–100, decimals allowed — this account's weekly line"
                    )
                } else {
                    thresholdMenu(for: p, fb: fb)
                }

                Spacer()

                if ChainEdit.offersPerMemberKnobs(isCodex: p.isCodex) {
                    lastResortToggle(p, on: fb.lastResort)
                }
                moveButton(p, up: true, disabled: fb.position <= 1)
                moveButton(p, up: false, disabled: fb.position >= chain.count)
                glyphButton("minus.circle", tint: Theme.danger, help: "Remove from chain") {
                    model.requestRemove(p.name, fromChain: true)
                }
            } else {
                Spacer()
                Button { model.fallbackAdd(p.name) } label: {
                    Label("Add", systemImage: "plus.circle")
                        .font(Theme.body).foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .help(ChainEdit.addHint)
            }
        }
        .frame(height: rowHeight)
    }

    // A capsule menu showing the current threshold; presets come from ChainEdit.
    private func thresholdMenu(for p: ProfileStatus, fb: FallbackInfo) -> some View {
        Menu {
            ForEach(ChainEdit.thresholdPresets, id: \.self) { v in
                Button(ChainEdit.thresholdLabel(v)) { model.setThreshold(p.name, v) }
            }
            Divider()
            Button(ChainEdit.customLabel) {
                model.beginThresholdEdit(.fiveHour(p.name), current: "\(Int(fb.threshold))")
            }
        } label: {
            HStack(spacing: 4) {
                Text(ChainEdit.currentThresholdLabel(fb.threshold)).monospacedDigit()
                Image(systemName: "chevron.down").font(.system(size: 12))
            }
            .font(Theme.body)
            .padding(.vertical, 4).padding(.horizontal, 11)
            .frame(minHeight: rowHeight - 6)
            .background(Color.primary.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .help(ChainEdit.thresholdLegend)
    }

    /// The stand-in for `thresholdMenu` where no 5h threshold applies (a codex
    /// member, or a claude plan with no 5h limit): the same capsule geometry so rows
    /// stay aligned, but flat and unclickable — no chevron, no menu, a fainter
    /// ground. It reads as a value the chain imposes, not one set here.
    private func inertLineChip(_ weeklyLine: Double, legend: String) -> some View {
        Text(ChainEdit.weeklyLineChipLabel(weeklyLine))
            .font(Theme.body).monospacedDigit().foregroundStyle(.secondary)
            .padding(.vertical, 4).padding(.horizontal, 11)
            .frame(minHeight: rowHeight - 6)
            .background(Color.primary.opacity(0.035), in: Capsule())
            .help(legend)
    }

    private var legends: some View {
        VStack(alignment: .leading, spacing: 1) {
            if harness == .codex {
                Text(ChainEdit.codexMemberLegend)
            } else {
                Text(ChainEdit.thresholdLegend)
                if orderedConfigProfiles.contains(where: {
                    $0.fallback != nil && !ChainEdit.offersFiveHourThreshold($0)
                }) {
                    Text(ChainEdit.noFiveHourMemberLegend)
                }
                Text(ChainEdit.lastResortLegend)
            }
        }
        .font(Theme.sub).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 2)
    }

    // A flag toggle for the member's exclusive last-resort flag (§7) — filled + accent
    // when on, hollow + secondary when off. Threshold-independent (set_last_resort).
    private func lastResortToggle(_ p: ProfileStatus, on: Bool) -> some View {
        glyphButton(on ? "flag.fill" : "flag",
                    tint: on ? Theme.accent : .secondary,
                    help: ChainEdit.lastResortLegend) {
            model.setLastResort(p.name, !on)
        }
    }

    private func moveButton(_ p: ProfileStatus, up: Bool, disabled: Bool) -> some View {
        glyphButton(up ? "chevron.up" : "chevron.down",
                    tint: disabled ? Color.primary.opacity(0.2) : .secondary,
                    help: up ? "Move earlier" : "Move later") {
            model.fallbackMove(p.name, up: up)
        }
        .disabled(disabled)
    }

    // A 22×22pt glyph inside a 28pt hit target (§7 hit-target standard).
    private func glyphButton(_ symbol: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(tint)
                .frame(width: rowHeight, height: rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Weekly line (chain-wide, clauth set_weekly_threshold)

    /// The chain-wide weekly (7d) line: label + preset capsule (with Custom…),
    /// or the inline editor while a custom value is being typed. One value for
    /// the whole chain — auto-switch gates BOTH walk directions on it.
    private var weeklyRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text("Weekly limit")
                    .font(Theme.body).fontWeight(.medium)
                if model.thresholdEdit == .weekly {
                    customThresholdField(
                        valid: ChainEdit.parseWeeklyLine(model.thresholdDraft) != nil,
                        help: "50–100, decimals allowed"
                    )
                } else {
                    weeklyMenu
                }
                Spacer()
            }
            .frame(height: rowHeight)
            Text(ChainEdit.weeklyLegend)
                .font(Theme.sub).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var weeklyMenu: some View {
        let current = status.weeklySwitchThreshold ?? ChainEdit.defaultWeeklyLine
        return Menu {
            ForEach(ChainEdit.weeklyPresets, id: \.self) { v in
                Button(ChainEdit.weeklyLabel(v)) { model.setWeeklyThreshold(v) }
            }
            Divider()
            Button(ChainEdit.customLabel) {
                model.beginThresholdEdit(.weekly, current: ChainEdit.weeklyLabel(current)
                    .replacingOccurrences(of: "%", with: ""))
            }
        } label: {
            HStack(spacing: 4) {
                Text(ChainEdit.weeklyLabel(current)).monospacedDigit()
                Image(systemName: "chevron.down").font(.system(size: 12))
            }
            .font(Theme.body)
            .padding(.vertical, 4).padding(.horizontal, 11)
            .frame(minHeight: rowHeight - 6)
            .background(Color.primary.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .help(ChainEdit.weeklyLegend)
    }

    /// The shared inline custom-value field (§7): a compact capsule TextField.
    /// ⏎ commits through the model (which validates via the same pure parsers
    /// the socket mirrors); ⎋ cancels; invalid input tints the field DANGER and
    /// keeps it open. `help` names the legal band.
    private func customThresholdField(valid: Bool, help: String) -> some View {
        HStack(spacing: 5) {
            TextField("", text: Binding(
                get: { model.thresholdDraft },
                set: { model.thresholdDraft = $0 }
            ))
            .textFieldStyle(.plain)
            .font(Theme.body.monospacedDigit())
            .multilineTextAlignment(.trailing)
            .frame(width: 53)
            .onSubmit { model.commitThresholdEdit() }
            .onExitCommand { model.cancelThresholdEdit() }
            Text("%").font(Theme.body).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4).padding(.horizontal, 11)
        .frame(minHeight: rowHeight - 6)
        .background(Color.primary.opacity(0.07), in: Capsule())
        .overlay(Capsule().strokeBorder(
            valid ? Theme.accent.opacity(0.6) : Theme.danger, lineWidth: 1))
        .help(help)
    }

    // MARK: - Wrap-off as an outcome-language radio (§7)

    private var wrapOffRadio: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("When every account is over its limit")
                .font(Theme.body).fontWeight(.medium)
            radioOption(ChainEdit.stayOnLastLabel, detail: nil, selected: !status.wrapOff) {
                if status.wrapOff { model.setWrapOff(false) }
            }
            radioOption(ChainEdit.switchEverythingOffLabel,
                        detail: ChainEdit.switchEverythingOffDetail,
                        selected: status.wrapOff) {
                if !status.wrapOff { model.setWrapOff(true) }
            }
        }
    }

    private func radioOption(_ title: String, detail: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(selected ? Theme.accent : Color.secondary)
                    .frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Theme.body)
                    if let detail {
                        Text(detail).font(Theme.sub).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
