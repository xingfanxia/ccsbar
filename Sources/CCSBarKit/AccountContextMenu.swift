import AppKit
import SwiftUI

/// The right-click context menu carried by every account row (design §7 — the FAST
/// PATH). Native `NSMenu` metrics give the full chain-edit vocabulary at free 13/24pt
/// without opening the Configure disclosure: switch, per-account refresh, a codex
/// account's use-a-reset, add/remove, reorder, the "Leave chain at ▸" preset submenu,
/// and copy-name. 80% of edits never open an editor.
///
/// Rendered inside `.contextMenu { AccountContextMenu(...) }`, so the body is menu
/// items, not chrome. Commands route through `StatusModel` (same socket path as the
/// disclosure); removal goes through `requestRemove` so the armed-member confirm fires.
struct AccountContextMenu: View {
    @ObservedObject var model: StatusModel
    let p: ProfileStatus
    let status: DaemonStatus

    var body: some View {
        // Switch — hidden for the active account (nothing to switch to) and disabled
        // for an auth-broken target (a revoked login must never be a switch target).
        if !p.active {
            // Honest about the CLI-fallback path when the daemon is down (matches
            // DetailCard) — a switch still works via `clauth <name>`, but auto-switch
            // stays inactive until the daemon restarts.
            // Broken accounts can't be a switch target; the "Log in again" item below
            // owns the recovery CTA, so this just states the state (no dead-end CLI hint).
            let switchTitle = p.authBroken ? "Login expired"
                : model.daemonReachable ? "Switch to \(p.name)"
                : "Switch to \(p.name) via CLI (daemon offline)"
            Button(switchTitle) {
                // Inspect FIRST so a live-session arm surfaces its Confirm button in
                // the detail card (the arm-confirm affordance is keyed to the
                // inspected profile) — otherwise a context-menu switch that arms
                // would strand the confirm and silently time out.
                model.inspect(p.name)
                model.switchTo(p.name)
            }
            // Disabled while ANY switch is in flight (matching DetailCard's gate):
            // the machine ignores a mid-pending request, so an enabled item whose
            // tap silently no-ops reads as broken.
            .disabled(p.authBroken || model.switchInFlight)
        }
        Button("Refresh \(p.name)") { model.refresh(p.name) }
            .disabled(!model.daemonReachable)

        // Spend a banked codex usage-limit reset (`clauth limit-reset`). Only on a
        // codex row with a count above zero — the same rule as the row's reset
        // chip. The item only LISTS the account's resets (`--list`, nothing
        // spent); the row then asks which (when several) and confirms the one
        // named. CLI-only, so it works with the daemon down.
        if StatusModel.offersUseReset(p), let available = p.codexResetCredits {
            Button(StatusModel.useResetMenuTitle(available)) {
                model.requestReset(p.name)
            }
            .disabled(model.useResetBlocked)
        }

        // Reauth (AUTH-3) — for OAuth (anthropic) accounts and codex profiles;
        // third-party api-key profiles have no login to renew. Offered generally,
        // not just when broken, so a flaky login can be refreshed proactively. The
        // in-flight state shows in the panel-top banner (global), so this is
        // visible even when the inspected card isn't the reauth surface.
        if p.provider == "anthropic" {
            Button(p.authBroken ? "Log in again (browser)" : "Re-authenticate (browser)") {
                model.inspect(p.name)
                model.reauth(p.name)
            }
            .disabled(model.reauthInFlight != nil)
            // CLA-SPLIT: install/replace the long-lived token (`claude
            // setup-token` mint). Opens the paste banner; verb-aware so
            // replacing an existing sidecar reads as what it is.
            Button(SessionToken.state(profile: p.name) == .none
                ? "Install long-lived token…" : "Replace long-lived token…") {
                model.inspect(p.name)
                model.beginSetupToken(p.name)
            }
            .disabled(model.reauthInFlight != nil)
        } else if p.isCodex {
            // TABS-1: a codex profile has TWO recovery doors — a fresh PKCE browser
            // sign-in, or the instant re-capture of whatever login codex currently
            // holds (useful after signing in inside codex itself).
            Button(p.authBroken ? "Log in again (browser)" : "Re-authenticate (browser)") {
                model.inspect(p.name)
                model.reauth(p.name, codex: true, mode: .browser)
            }
            .disabled(model.reauthInFlight != nil)
            Button("Re-capture from codex login") {
                model.inspect(p.name)
                model.reauth(p.name, codex: true, mode: .capture)
            }
            .disabled(model.reauthInFlight != nil)
        }

        // Rename the profile (socket-only — needs a live daemon). Opens the inline
        // rename banner; any provider can be renamed.
        Button("Rename…") { model.beginRename(p.name) }
            .disabled(!model.daemonReachable)

        Divider()

        // Chain membership + ordering (socket-only — need a live daemon).
        chainItems

        Divider()

        Button("Copy account name") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(p.name, forType: .string)
        }

        Divider()

        // Delete the PROFILE (not just its chain membership) — `clauth delete`,
        // credentials and all, behind the armed confirm banner. CLI-only, so it
        // works with the daemon down; a live `clauth start` session still
        // refuses it CLI-side (never `--force`) and the refusal surfaces
        // verbatim. Disabled while a delete, switch, login, OR rename is in
        // flight: `clauth login` runs outside the state flock for its whole
        // browser wait, so a concurrent delete would race the profile dir.
        Button("Delete account…", role: .destructive) {
            model.requestDelete(p.name)
        }
        .disabled(model.deleteInFlight != nil || model.switchInFlight
            || model.loginInFlight != nil || model.renaming != nil)
    }

    @ViewBuilder private var chainItems: some View {
        let reachable = model.daemonReachable
        if let fb = p.fallback {
            // A codex member has no per-member judgment to offer: clauth REFUSES
            // set_threshold / set_last_resort / set_member_weekly and the gates on
            // one, because its walk hands every member the chain-wide weekly line.
            // So the menu STATES that line instead of offering four controls the
            // daemon would reject. Order and membership stay editable below — those
            // are the codex chain's real knobs.
            if ChainEdit.offersPerMemberKnobs(isCodex: p.isCodex) {
                claudeMemberKnobs(fb, reachable: reachable)
            } else {
                Text(ChainEdit.weeklyLineChipLabel(status.weeklyLine(for: .codex)))
            }

            Button("Move up") { model.fallbackMove(p.name, up: true) }
                .disabled(!reachable || fb.position <= 1)
            // The tail bound is the profile's OWN harness's chain (TABS-1) — a
            // codex member's position indexes codex_fallback_chain, and the claude
            // chain's length would wrongly enable/disable it.
            Button("Move down") { model.fallbackMove(p.name, up: false) }
                .disabled(!reachable || fb.position >= status.chain(for: p.harnessKind).count)

            Button("Remove from chain") { model.requestRemove(p.name) }
                .disabled(!reachable)
        } else {
            Button("Add to chain") { model.fallbackAdd(p.name) }
                .disabled(!reachable)
        }
    }

    /// The four per-member knobs, claude-only by construction — each one maps to a
    /// clauth socket command that refuses a codex member with a reason.
    @ViewBuilder
    private func claudeMemberKnobs(_ fb: FallbackInfo, reachable: Bool) -> some View {
        // A plan with no 5h limit: the 5h leave-at threshold is read by nothing,
        // so state the weekly line that governs it (as a codex member's menu
        // does); every knob below still applies.
        if !ChainEdit.offersFiveHourThreshold(p) {
            Text(ChainEdit.weeklyLineChipLabel(status.memberWeeklyLine(p)))
        } else {
            leaveChainAtMenu(fb, reachable: reachable)
        }

        // Toggle the exclusive last-resort flag (clauth set_last_resort) — a
        // checkmark shows the current state. Independent of the threshold above.
        Button {
            model.setLastResort(p.name, !fb.lastResort)
        } label: {
            if fb.lastResort {
                Label(ChainEdit.lastResortLabel, systemImage: "checkmark")
            } else {
                Text(ChainEdit.lastResortLabel)
            }
        }
        .disabled(!reachable)

        // WKO: this member's own weekly line (clauth set_member_weekly). The
        // chain-wide `Weekly limit` (Configure disclosure) stays the default; an
        // override replaces it for this account only.
        Menu(ChainEdit.memberWeeklyMenuLabel) {
            Button {
                model.setMemberWeekly(p.name, nil)
            } label: {
                let follow = ChainEdit.followChainDefaultLabel(
                    status.weeklyLine(for: .claude))
                if fb.weeklyThreshold == nil {
                    Label(follow, systemImage: "checkmark")
                } else {
                    Text(follow)
                }
            }
            Divider()
            ForEach(ChainEdit.weeklyPresets, id: \.self) { v in
                Button {
                    model.setMemberWeekly(p.name, v)
                } label: {
                    if fb.weeklyThreshold == v {
                        Label(ChainEdit.weeklyLabel(v), systemImage: "checkmark")
                    } else {
                        Text(ChainEdit.weeklyLabel(v))
                    }
                }
            }
            Divider()
            Button(ChainEdit.customLabel) {
                model.beginThresholdEdit(
                    .memberWeekly(p.name),
                    current: fb.weeklyThreshold.map { "\(Int($0))" } ?? "")
            }
        }
        .disabled(!reachable)

        // SCW-2 per-account usage gates — checkmark = the check applies.
        Button {
            model.setCheckWeekly(p.name, !fb.checkWeekly)
        } label: {
            if fb.checkWeekly {
                Label(ChainEdit.weeklyGateLabel, systemImage: "checkmark")
            } else {
                Text(ChainEdit.weeklyGateLabel)
            }
        }
        .disabled(!reachable)
        Button {
            model.setCheckScoped(p.name, !fb.checkScoped)
        } label: {
            if fb.checkScoped {
                Label(ChainEdit.scopedGateLabel, systemImage: "checkmark")
            } else {
                Text(ChainEdit.scopedGateLabel)
            }
        }
        .disabled(!reachable)
    }

    /// The per-member 5h leave-at threshold (clauth set_threshold).
    private func leaveChainAtMenu(_ fb: FallbackInfo, reachable: Bool) -> some View {
        Menu("Leave chain at") {
            ForEach(ChainEdit.thresholdPresets, id: \.self) { v in
                Button {
                    model.setThreshold(p.name, v)
                } label: {
                    // A checkmark on the current threshold (NSMenu shows it inline).
                    if Int(fb.threshold) == v {
                        Label(ChainEdit.thresholdLabel(v), systemImage: "checkmark")
                    } else {
                        Text(ChainEdit.thresholdLabel(v))
                    }
                }
            }
            Divider()
            // Free-typed percent — the field lives in the Configure disclosure,
            // so this arms it and opens the panel there.
            Button(ChainEdit.customLabel) {
                model.beginThresholdEdit(.fiveHour(p.name), current: "\(Int(fb.threshold))")
            }
        }
        .disabled(!reachable)
    }
}
