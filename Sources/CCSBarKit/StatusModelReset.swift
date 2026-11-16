import SwiftUI

/// The codex use-a-reset half of `StatusModel`: a codex account's banked
/// usage-limit resets, listed from the row's context menu (`clauth limit-reset
/// <name> --list`), chosen in the row when there are several, confirmed in the
/// row naming the one reset, then spent with `clauth limit-reset <name> <id>
/// --yes`. clauth never picks a reset itself, so nothing is spent without an
/// explicit confirm naming one. Stored properties stay in the class
/// declaration; this file is same-type extensions only.
extension StatusModel {
    typealias LimitResetRow = DaemonClient.LimitResetRow

    // MARK: - Visibility + gating (pure)

    /// Whether a row's context menu offers "Use a usage-limit reset…": a codex
    /// row whose daemon-carried count is above zero. Keyed on the SAME
    /// predicate as the row's reset chip (`CodexStrip.bankedCount`), so the
    /// menu never offers a reset the row doesn't show, or the reverse — nil
    /// (older daemon, no poll yet) and 0 both hide it. Main-actor like
    /// `bankedCount` (a `View` static); every caller is a view or the model.
    static func offersUseReset(_ p: ProfileStatus) -> Bool {
        p.isCodex && CodexStrip.bankedCount(p) != nil
    }

    /// The context-menu title. The count rides in it so the choice is informed
    /// before the listing runs.
    nonisolated static func useResetMenuTitle(_ available: Int) -> String {
        "Use a usage-limit reset… (\(available) left)"
    }

    /// A listing or a spend may not start while another listing or spend, a
    /// delete, or a login spawn is in flight: a delete or a login rewrites the
    /// very profile whose stored login `clauth limit-reset` reads. One gate for
    /// the menu item AND the row's "Use reset", so neither is an enabled
    /// control that silently no-ops.
    var useResetBlocked: Bool {
        resetInFlight != nil || resetListInFlight != nil || deleteInFlight != nil || loginInFlight != nil
    }

    // MARK: - List, then choose

    /// The menu item: list `name`'s resets (one read, nothing spent), then ask
    /// in the row. No table, or no row clauth reads `ready` with a whole id →
    /// the error banner in clauth's own words. One spendable reset → straight
    /// to the confirm naming it; several → the row asks which. `runList` is
    /// injected so the routing is testable without a spawn.
    func requestReset(
        _ name: String,
        runList: (@Sendable (String) async -> DaemonClient.ResetListOutcome)? = nil
    ) {
        guard !useResetBlocked else { return }
        pendingReset = nil
        let runner = runList ?? { await DaemonClient.listResets($0) }
        resetListInFlight = name
        lastCommandError = nil
        errorClearTask?.cancel()
        Task { [weak self] in
            let outcome = await runner(name)
            guard let self else { return }
            self.resetListInFlight = nil
            switch outcome {
            case .listed(let rows):
                self.armReset(name, listing: rows)
            case .failed(let message):
                self.showError(message)
            case .unreachable:
                self.showError("Couldn't find the clauth binary. Run `clauth limit-reset \(name)` in a terminal.")
            }
        }
    }

    /// Arm the row's question over a landed listing (also the snapshot's way in).
    func armReset(_ name: String, listing rows: [LimitResetRow]) {
        let offers = rows.filter(\.spendable)
        guard !offers.isEmpty else {
            showError(Self.noSpendableReset(name, rows))
            return
        }
        resetListing = rows
        chosenResetID = offers.count == 1 ? offers[0].id : nil
        pendingReset = name
    }

    /// The resets the row offers, in the listing's order.
    var resetOffers: [LimitResetRow] { resetListing.filter(\.spendable) }

    /// The reset the confirm names, while it is still one on offer.
    var chosenReset: LimitResetRow? {
        chosenResetID.flatMap { id in resetOffers.first { $0.id == id } }
    }

    /// Pick one of several: the row moves on to the confirm naming it.
    func chooseReset(_ id: String) {
        guard resetOffers.contains(where: { $0.id == id }) else { return }
        chosenResetID = id
    }

    /// Cancel at either step. Pure local state: nothing was spent.
    func cancelReset() { pendingReset = nil }

    /// Drop the arm once its target can't be confirmed in the latest status:
    /// gone, renamed away, out of resets, or no status at all. Called wherever
    /// status is republished, so a stale arm is CLEARED rather than merely
    /// hidden — otherwise a new reset granted days later (or a new account
    /// taking the name) would bring the question back with nobody having asked.
    func dropStaleResetArm(against published: DaemonStatus?) {
        guard let armed = pendingReset else { return }
        if !(published?.profiles.first(where: { $0.name == armed }).map(Self.offersUseReset) ?? false) {
            pendingReset = nil
        }
    }

    /// The pending profile, while its row may still ask about it — nil when
    /// the target vanished (renamed, deleted) or its count dropped to zero
    /// while the question sat open. Same self-healing the delete confirm has:
    /// a confirm must never outlive the thing it asks about.
    private var pendingResetTarget: ProfileStatus? {
        guard let name = pendingReset,
              let p = listProfiles.first(where: { $0.name == name }),
              Self.offersUseReset(p)
        else { return nil }
        return p
    }

    /// The chooser for the pending profile, while several resets are on offer
    /// and none is chosen yet.
    var pendingResetChoices: ResetChoices? {
        guard let p = pendingResetTarget, chosenReset == nil, !resetOffers.isEmpty else { return nil }
        return ResetChoices(
            prompt: Self.chooseResetPrompt(p.name, listing: resetListing), offers: resetOffers)
    }

    /// The confirm copy for the chosen reset, or nil when none is chosen or
    /// the target can no longer be asked about.
    var pendingResetPrompt: String? {
        guard let p = pendingResetTarget, let reset = chosenReset else { return nil }
        return Self.useResetPrompt(
            p.name, reset: reset,
            fiveHourPct: p.fiveHour?.utilizationPct, weeklyPct: p.sevenDay?.utilizationPct)
    }

    // MARK: - Copy (pure)

    /// One offered reset as the chooser's button reads it, in the listing's
    /// own words: label · what it resets · when it expires.
    nonisolated static func resetOfferLine(_ r: LimitResetRow) -> String {
        [resetLabel(r), shownCell(r.resets), expiryPhrase(r)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// The chooser's question, plus what the listing held but does not offer
    /// (a used grant, a cooldown, a cut id), so a count on the row that is
    /// larger than the buttons is explained.
    nonisolated static func chooseResetPrompt(_ name: String, listing: [LimitResetRow]) -> String {
        var prompt = "Which usage-limit reset should '\(name)' use? A used reset can't be returned."
        if let skipped = notOfferedSummary(listing) {
            prompt += " Not offered: \(skipped)."
        }
        return prompt
    }

    /// The confirm copy: which reset, on whose account, what it resets and
    /// when it expires (clauth's own cells), the current usage (a reset is
    /// worth the most when the windows are nearly spent), and that it is
    /// final. The figures say "used" in words, so they read the same whichever
    /// axis the panel is counting on.
    nonisolated static func useResetPrompt(
        _ name: String, reset: LimitResetRow, fiveHourPct: Double?, weeklyPct: Double?
    ) -> String {
        var prompt = resetLabel(reset).map { "Use “\($0)” on '\(name)'?" }
            ?? "Use a usage-limit reset on '\(name)'?"
        let effect = [
            shownCell(reset.resets).map { "resets \($0)" },
            expiryPhrase(reset).map { $0 == "no expiry" ? "has no expiry" : $0 },
        ].compactMap { $0 }
        if !effect.isEmpty {
            prompt += " It \(effect.joined(separator: " and "))."
        }
        let now = [
            fiveHourPct.map { "5h \(Int($0.rounded()))%" },
            weeklyPct.map { "weekly \(Int($0.rounded()))%" },
        ].compactMap { $0 }
        if !now.isEmpty {
            prompt += " Now: \(now.joined(separator: " · ")) used."
        }
        prompt += " A used reset can't be returned."
        return prompt
    }

    /// The error copy when a listing held nothing to offer: clauth's STATE
    /// words for what it did hold, and — for a cut id — that it was not sent.
    nonisolated static func noSpendableReset(_ name: String, _ listing: [LimitResetRow]) -> String {
        guard let skipped = notOfferedSummary(listing) else {
            return "No usage-limit resets available on '\(name)'."
        }
        var message = "No usage-limit reset on '\(name)' can be used now (\(skipped))."
        if listing.contains(where: \.idIsCut) {
            message += " clauth cut a reset's id short, so it was not sent;"
                + " run `clauth limit-reset \(name)` in a terminal."
        }
        return message
    }

    /// The not-offered rows grouped by why, in listing order: "used ·
    /// 2 cooldown 2h · id cut short". nil when every row is offered.
    nonisolated private static func notOfferedSummary(_ listing: [LimitResetRow]) -> String? {
        var reasons: [(String, Int)] = []
        for row in listing where !row.spendable {
            let why = row.idIsCut ? "id cut short" : row.state
            if let i = reasons.firstIndex(where: { $0.0 == why }) {
                reasons[i].1 += 1
            } else {
                reasons.append((why, 1))
            }
        }
        guard !reasons.isEmpty else { return nil }
        return reasons.map { $0.1 == 1 ? $0.0 : "\($0.1) \($0.0)" }.joined(separator: " · ")
    }

    /// A title worth quoting, or nil for clauth's generic fallbacks.
    nonisolated private static func resetLabel(_ r: LimitResetRow) -> String? {
        ["usage-limit reset", "limit reset", "-", ""].contains(r.label) ? nil : r.label
    }

    /// A cell clauth filled, or nil for its `-` placeholder.
    nonisolated private static func shownCell(_ cell: String) -> String? {
        cell.isEmpty || cell == "-" ? nil : cell
    }

    /// "expires <stamp>", "no expiry" (codex says so), or nil (claude's `-`).
    nonisolated private static func expiryPhrase(_ r: LimitResetRow) -> String? {
        if r.expires == "no expiry" { return "no expiry" }
        return shownCell(r.expires).map { "expires \($0)" }
    }

    // MARK: - Spend

    /// Commit the confirmed reset: spawn `clauth limit-reset <name> <id>
    /// --yes` with the id the confirm named. CLI-only (no socket verb), so it
    /// works with the daemon down. On success the neutral notice carries
    /// clauth's own summary and — when the daemon is reachable — a forced
    /// re-poll of that account, so its bars and count update now rather than at
    /// the next ~90s refetch. A failure is clauth's own words in the error
    /// banner. Never retried: an unconfirmed outcome retried could spend a
    /// second reset. For the same reason a failure (which may be unconfirmed —
    /// the consume may have landed) also forces a QUIET re-poll, so the menu's
    /// count stops showing the pre-spend figure without the re-poll clearing
    /// the error banner. `runReset(name, id)` and `repoll(name, quiet)` are
    /// injected so outcome routing is testable without spawning or touching
    /// the socket.
    func confirmReset(
        runReset: (@Sendable (String, String) async -> DaemonClient.UseResetOutcome)? = nil,
        repoll: (@MainActor (String, _ quiet: Bool) -> Void)? = nil
    ) {
        guard let name = pendingReset else { return }
        // Blocked: the armed state survives, so the user can confirm once the
        // in-flight spawn settles (the row's button shows the same gate).
        guard !useResetBlocked else { return }
        // The target may have vanished, or run out of resets, while the
        // confirm sat open — firing at it is a guaranteed refusal, so drop the
        // arm.
        guard pendingResetTarget != nil else {
            pendingReset = nil
            return
        }
        // No reset chosen yet: nothing was confirmed, so nothing is spent and
        // the row keeps asking.
        guard let id = chosenReset?.id else { return }
        pendingReset = nil
        let runner = runReset ?? { await DaemonClient.useReset($0, id: $1) }
        // Same daemon-down policy as the login flows: the reset outcome stands;
        // a socket refresh would only raise a false "daemon unreachable" — the
        // next daemon tick picks it up.
        let repoll = repoll ?? { [weak self] name, quiet in
            guard let self, self.daemonReachable else { return }
            if quiet { self.refreshQuietly(name) } else { self.refresh(name) }
        }
        resetInFlight = name
        lastCommandError = nil
        errorClearTask?.cancel()
        Task { [weak self] in
            let outcome = await runner(name, id)
            guard let self else { return }
            self.resetInFlight = nil
            switch outcome {
            case .used(let summary):
                self.showNotice(summary ?? "Used a usage-limit reset on '\(name)'.")
                repoll(name, false)
            case .failed(let message):
                self.showError(message)
                repoll(name, true)
            case .unreachable:
                self.showError("Couldn't find the clauth binary. Run `clauth limit-reset \(name)` in a terminal.")
            }
        }
    }
}

/// The row's "which reset?" question: its copy and the resets offered, in
/// the listing's order.
struct ResetChoices: Equatable {
    let prompt: String
    let offers: [DaemonClient.LimitResetRow]
}
