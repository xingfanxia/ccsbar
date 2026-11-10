import Foundation

/// The menu-bar label as a PURE priority ladder (CBAR4-6, design §6). ALL state is
/// encoded in SF Symbol SHAPE, never color — the menu bar template-renders and
/// flattens custom hues, so a gauge/warning/rotation/power/bolt-slash glyph is the
/// only reliable state channel. The `%` (drawn only when the fleet image has
/// nothing to show) means the ACTIVE account's 5h window — its weekly one on a
/// plan with no 5h limit — the same number the forecast sentence explains.
///
/// Priority (highest wins): dead > switch-in-flight > rotation-flash > wrap-off-all
/// > no-status > 5h≥threshold > 5h≥0.8×threshold > (normal), with an auto-switch-
/// disarmed bolt-slash APPENDED to the normal rungs.
enum MenuBarLabelLadder {
    /// A resolved label. The view maps `symbol`/`trailingSymbol` to SF Symbols and
    /// renders `text` in 13pt monospaced-digit; `nearThresholdDot` draws the small
    /// gauge dot badge; `availabilityDot` is the third-party up/down dot.
    struct Spec: Equatable, Sendable {
        var symbol: String
        var text: String
        var trailingSymbol: String? = nil
        var nearThresholdDot: Bool = false
        var availabilityDot: Bool? = nil // nil = none; true/false = up/down
        /// FLEET-1: draw [`FleetBars`] in place of the gauge glyph.
        ///
        /// Only the ordinary rungs (9 / 7 / 6 — a live daemon reporting a
        /// healthy or loaded active account) set this. The exceptional rungs
        /// keep their glyph, because the glyph IS the state there: a warning
        /// triangle for a dead daemon, an ellipsis mid-switch, the rotation
        /// arrows, `powersleep` for all-off. Trading one of those for a pair of
        /// fleet bars would hide the one thing the operator has to act on
        /// behind a number that is merely interesting.
        var showsFleetBars: Bool = false
    }

    private static let gauge = "gauge.with.dots.needle.bottom.50percent"
    private static let gaugeHigh = "gauge.with.dots.needle.bottom.100percent"

    static func spec(
        status: DaemonStatus?,
        switchInFlight: Bool,
        rotationFlash: String?,
        now: Date
    ) -> Spec {
        let genAge = status.flatMap { Theme.parseISO($0.generatedAt) }.map { now.timeIntervalSince($0) }
        let dead = genAge.map { LivenessLadder.freshness(ageSeconds: $0) == .dead } ?? false

        // (1) DAEMON DEAD — frozen numbers must never impersonate live ones: withhold
        // the %, show the frozen age with a warning triangle.
        if let s = status, dead {
            return Spec(symbol: "exclamationmark.triangle.fill",
                        text: "\(name(s)) \(coarseAge(genAge ?? 0))")
        }
        // (2) SWITCH IN FLIGHT — current label + trailing ellipsis.
        if switchInFlight {
            return Spec(symbol: gauge, text: "\(status.map(name) ?? "")…")
        }
        // (3) ROTATION FLASH — the auto-switch heartbeat, visible without opening up.
        if let rotated = rotationFlash {
            return Spec(symbol: "arrow.left.arrow.right", text: truncated(rotated))
        }
        // (4) WRAP-OFF ALL-OFF — daemon alive, no active account.
        if let s = status, s.activeProfile == nil {
            return Spec(symbol: "powersleep", text: "off")
        }
        // (5) NO status.json — bare gauge, nothing to report. INT-2: the menu-bar %
        // is the claude slot's — a codex profile can ALSO be `active` (independent
        // slot), so skip codex here so the label can't flip to the codex account
        // depending on daemon array order. (A dedicated codex rung is deferred.)
        guard let s = status, let active = s.profiles.first(where: { $0.active && !$0.isCodex }) else {
            return Spec(symbol: gauge, text: "")
        }

        // Third-party active: availability dot, never a %.
        if active.provider != "anthropic" {
            return Spec(symbol: gauge, text: truncated(active.name),
                        availabilityDot: active.thirdParty?.available ?? false)
        }

        // (8) auto-switch DISARMED (chain empty, or non-empty with zero armed) —
        // appended to whatever the normal rung is, so a broken chain shows from the bar.
        let armedCount = s.profiles.filter { $0.fallback?.armed == true }.count
        let disarmed = s.fallbackChain.isEmpty || armedCount == 0
        let trailing = disarmed ? "bolt.slash" : nil

        // The figure and the line it is judged against. A plan with no 5h limit
        // (Claude's top plan since 2026-11, `weeklyHero`) reads its WEEK against
        // the weekly line its member leaves at — the same pair its row's hero bar
        // draws. Otherwise the 5h window against the member's 5h threshold.
        let reading: (pct: Double, threshold: Double)? = active.weeklyHero
            ? active.sevenDay.map {
                ($0.utilizationPct, active.fallback == nil ? 100 : s.memberWeeklyLine(active))
            }
            : active.fiveHour.map { ($0.utilizationPct, active.fallback?.threshold ?? 100) }

        // No window to read — none yet, or the 5h one lapsed while the usage
        // endpoint is rate-limiting the poll. The pool figure reads the WEEK,
        // which is usually still there, so the ordinary fleet label stands; the
        // gauge + name form is only its fallback, never a no-data state of its own.
        guard let reading else {
            return Spec(symbol: gauge, text: truncated(active.name), trailingSymbol: trailing,
                        showsFleetBars: true)
        }
        let (pct, threshold) = reading
        let text = "\(truncated(active.name)) \(Int(pct.rounded()))%"

        // (6) figure ≥ threshold, (7) ≥ 0.8×threshold, (9) normal.
        if pct >= threshold {
            return Spec(
                symbol: gaugeHigh,
                text: text,
                trailingSymbol: trailing,
                showsFleetBars: true
            )
        }
        if pct >= 0.8 * threshold {
            return Spec(
                symbol: gauge,
                text: text,
                trailingSymbol: trailing,
                nearThresholdDot: true,
                showsFleetBars: true
            )
        }
        return Spec(symbol: gauge, text: text, trailingSymbol: trailing, showsFleetBars: true)
    }

    /// The active account name, tail-truncated to the label's 12-char budget.
    private static func name(_ s: DaemonStatus) -> String {
        // `active_profile` is the claude slot; the fallback skips codex profiles so it
        // resolves the same claude account (INT-2 — codex is an independent slot).
        truncated(s.activeProfile ?? s.profiles.first(where: { $0.active && !$0.isCodex })?.name ?? "")
    }

    private static func truncated(_ s: String) -> String {
        s.count <= 12 ? s : String(s.prefix(11)) + "…"
    }

    /// Coarse "Ns/Nm/Nh/Nd" for the frozen-age stamp on the dead label.
    private static func coarseAge(_ secs: Double) -> String {
        let s = Int(max(0, secs))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86_400 { return "\(s / 3600)h" }
        return "\(s / 86_400)d"
    }
}
