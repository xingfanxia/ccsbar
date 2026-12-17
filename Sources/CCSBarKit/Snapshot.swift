import AppKit
import SwiftUI

/// Headless render of `PanelView` (with mock data) to a PNG — a dev aid so the
/// panel's look can be reviewed without opening the menu bar. Invoked via
/// `ccsbar --snapshot <path>`; never part of the normal app run.
enum Snapshot {
    /// Back-compat: `--snapshot <path>` renders the healthy panel.
    @MainActor
    static func render(to path: String) { render(variant: "healthy", to: path) }

    /// Re-serialize the fixture with `generated_at` bumped to NOW, so a live-state
    /// render reads "live · updated now" instead of the fixture's fixed timestamp
    /// (which would show a misleading "frozen · updated Nd ago" on a hero image). Only
    /// the live variants use this; the dead/stale variants keep the old stamp on
    /// purpose. Falls back to the original data if the rewrite fails.
    private static func fixtureFreshened(from data: Data) -> Data {
        guard var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return data
        }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        dict["generated_at"] = fmt.string(from: Date())
        return (try? JSONSerialization.data(withJSONObject: dict)) ?? data
    }

    /// Which system appearance to render under — the README showcases both so the
    /// media matches the viewer's GitHub theme.
    enum Appearance: String {
        case light, dark
        var nsName: NSAppearance.Name { self == .dark ? .darkAqua : .aqua }
        var scheme: ColorScheme { self == .dark ? .dark : .light }
        /// The hairline panel border — light-on-dark vs dark-on-light.
        var border: Color { self == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.10) }
    }

    /// `PanelView` wrapped in a rounded "popover material" so the headless render
    /// resembles the live translucent menu-bar panel. Vibrancy blur is impossible
    /// headless, so a solid fill (windowBackgroundColor under the `appearance` set in
    /// `render`) with the panel's corner radius + a hairline border is the honest
    /// approximation. No outer padding — the 420pt panel keeps the 840px-at-2x media
    /// footprint; the rounded corners fall transparent.
    @MainActor
    private static func panelSurface(model: StatusModel, appearance: Appearance) -> some View {
        PanelView(model: model)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(appearance.border, lineWidth: 1)
            )
            .environment(\.colorScheme, appearance.scheme)
            .environment(\.snapshotRender, true)
    }

    /// Re-serialize the fixture with `clauth_version` swapped, for the skew variant.
    /// Fields are `let`, so this round-trips through a dictionary rather than mutating.
    private static func fixtureWithVersion(_ version: String, from data: Data) -> DaemonStatus? {
        guard var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        dict["clauth_version"] = version
        guard let bumped = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(DaemonStatus.self, from: bumped)
    }

    /// The fixture with codex's app-server daemon reported stale (the notice under
    /// the codex active line).
    private static func fixtureWithStaleCodexServer(from data: Data) -> DaemonStatus? {
        guard var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        dict["codex_app_server_stale"] = ["started_at": "2026-09-26T11:43:00+00:00"]
        guard let bumped = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(DaemonStatus.self, from: bumped)
    }

    /// Re-serialize the fixture with every "…fable…" window dropped from each profile —
    /// simulates the Fable trial ending (the daemon stops reporting the window), to
    /// verify the row + detail card collapse gracefully to 7d only.
    private static func fixtureWithoutFable(from data: Data) -> DaemonStatus? {
        guard var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var profiles = dict["profiles"] as? [[String: Any]] else {
            // A silent `?? mock` fallback would render the fable-PRESENT fixture while
            // claiming to be `no-fable` — flag it rather than mislead.
            FileHandle.standardError.write(Data("snapshot[no-fable]: fixture parse failed — falling back to fable-present\n".utf8))
            return nil
        }
        profiles = profiles.map { p in
            var p = p
            if let windows = p["windows"] as? [[String: Any]] {
                p["windows"] = windows.filter {
                    !(($0["label"] as? String)?.lowercased().contains("fable") ?? false)
                }
            }
            return p
        }
        dict["profiles"] = profiles
        guard let stripped = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(DaemonStatus.self, from: stripped)
    }

    /// Re-serialize the fixture for Claude plans with no 5h limit (the top plan
    /// since 2026-11), all three shapes side by side: `account-1` is that plan on
    /// a daemon that says so (`tier` "Ultra", `no_five_hour_limit`), `account-2`
    /// the same windows from a daemon that predates the flag (still "Max 20x" —
    /// today's live shape), and `account-3` an ordinary 5h plan, unchanged.
    private static func fixtureNoFiveHour(from data: Data) -> DaemonStatus? {
        guard var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var profiles = dict["profiles"] as? [[String: Any]] else {
            FileHandle.standardError.write(Data("snapshot[no-5h]: fixture parse failed\n".utf8))
            return nil
        }
        profiles = profiles.map { p in
            var p = p
            let name = p["name"] as? String
            guard name == "account-1" || name == "account-2",
                  let windows = p["windows"] as? [[String: Any]] else { return p }
            p["windows"] = windows.filter { ($0["label"] as? String) != "5h" }
            if name == "account-1" {
                p["tier"] = "Ultra"
                p["no_five_hour_limit"] = true
            }
            return p
        }
        dict["profiles"] = profiles
        guard let stripped = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(DaemonStatus.self, from: stripped)
    }

    /// Re-serialize the fixture with the first non-active anthropic profile's weekly
    /// window pinned to 100% — the real-world "week spent" case (a session with 5h
    /// headroom but its rolling weekly cap hit). Returns the (status, name-it-bumped)
    /// so the caller can inspect exactly the exhausted row (never drifting to a
    /// different one). nil if no such profile / no `7d` window exists to bump.
    private static func fixtureExhausted(from data: Data) -> (DaemonStatus, String)? {
        guard var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var profiles = dict["profiles"] as? [[String: Any]],
              let idx = profiles.firstIndex(where: {
                  ($0["active"] as? Bool) != true && ($0["provider"] as? String) == "anthropic"
              })
        else {
            FileHandle.standardError.write(Data("snapshot[spent]: no non-active anthropic profile to exhaust\n".utf8))
            return nil
        }
        var p = profiles[idx]
        let name = (p["name"] as? String) ?? ""
        guard var windows = p["windows"] as? [[String: Any]],
              windows.contains(where: { ($0["label"] as? String) == "7d" }) else {
            FileHandle.standardError.write(Data("snapshot[spent]: \(name) has no 7d window to pin — spent state NOT exercised\n".utf8))
            return nil
        }
        windows = windows.map { w in
            var w = w
            if (w["label"] as? String) == "7d" { w["utilization_pct"] = 100 }
            return w
        }
        p["windows"] = windows
        profiles[idx] = p
        dict["profiles"] = profiles
        guard let bumped = try? JSONSerialization.data(withJSONObject: dict),
              let status = try? JSONDecoder().decode(DaemonStatus.self, from: bumped) else { return nil }
        return (status, name)
    }

    /// Re-serialize the fixture with every codex-harness profile stripped (and the
    /// codex slot/chain nulled) — the TABS-1 first-run case: the Codex tab's
    /// empty-state door is what a fresh install actually shows, so it gets its own
    /// verifiable render.
    private static func fixtureWithoutCodex(from data: Data) -> DaemonStatus? {
        guard var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profiles = dict["profiles"] as? [[String: Any]] else {
            FileHandle.standardError.write(Data("snapshot[codex-empty]: fixture parse failed\n".utf8))
            return nil
        }
        dict["profiles"] = profiles.filter { ($0["harness"] as? String) != "codex" }
        dict["active_codex_profile"] = NSNull()
        dict["codex_fallback_chain"] = [String]()
        guard let stripped = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(DaemonStatus.self, from: stripped)
    }

    /// Re-serialize the fixture with the ACTIVE codex profile blocked the way the
    /// backend actually reports it since 2026-09: the weekly window full, the
    /// verdict a bare reason (`rate_limit_reached`, naming no window), and one
    /// reset credit banked. The Codex page's limit card — window named from the
    /// percentages, its reset, the banked line — gets its own verifiable render.
    private static func fixtureCodexLimited(from data: Data) -> DaemonStatus? {
        guard var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var profiles = dict["profiles"] as? [[String: Any]],
              let idx = profiles.firstIndex(where: {
                  ($0["harness"] as? String) == "codex" && ($0["active"] as? Bool) == true
              })
        else {
            FileHandle.standardError.write(Data("snapshot[codex-limited]: no active codex profile\n".utf8))
            return nil
        }
        profiles[idx]["codex_rate_limit_reached"] = "rate_limit_reached"
        profiles[idx]["codex_reset_credits"] = 1
        // The card only shows while the named window is LIVE (its reset ahead
        // of the clock — the same lapse gate the daemon applies), so the reset
        // is stamped relative to now rather than copied from the 2026-07 fixture.
        let resets = ISO8601DateFormatter().string(from: Date().addingTimeInterval(4 * 86_400 + 8 * 3_600))
        profiles[idx]["windows"] = [[
            "label": "7d", "utilization_pct": 100, "resets_at": resets,
        ]]
        dict["profiles"] = profiles
        guard let limited = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(DaemonStatus.self, from: limited)
    }

    /// Re-serialize the fixture with the first non-active profile's `auth_status`
    /// pinned to `"broken"` — the AUTH-3 dropped-login case. Returns (status, name)
    /// so the caller inspects exactly the broken row, whose detail card then shows the
    /// reauth surface ("login expired · Log in again").
    private static func fixtureAuthBroken(from data: Data, active: Bool) -> (DaemonStatus, String)? {
        guard var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var profiles = dict["profiles"] as? [[String: Any]],
              // Only OAuth (anthropic) accounts ever go auth_broken — mark one of those,
              // never a third-party api-key row (which has no login to renew). `active`
              // selects whether to break the ACTIVE account (the urgent case: its running
              // sessions are already failing) or a non-active one.
              let idx = profiles.firstIndex(where: {
                  (($0["active"] as? Bool) == true) == active
                      && ($0["provider"] as? String ?? "anthropic") == "anthropic"
              })
        else {
            FileHandle.standardError.write(Data("snapshot[reauth]: no \(active ? "active" : "non-active") anthropic profile to break\n".utf8))
            return nil
        }
        var p = profiles[idx]
        let name = (p["name"] as? String) ?? ""
        p["auth_status"] = "broken"
        profiles[idx] = p
        dict["profiles"] = profiles
        // Re-publish the forecast over the now-broken chain. The daemon SKIPS an
        // auth-broken member when it walks the chain (ForecastEngine mirror of
        // fallback.rs:348), so a static fixture forecast still pointing at the account
        // we just broke would render a self-contradicting hero ("would switch to
        // <the account whose login just dropped>"). Re-derive via the line-pinned
        // mirror so the demo publishes exactly what a real daemon would — for the
        // 3-account fixture this correctly rolls account-1 → (skip broken account-2) →
        // account-3.
        if let bumped0 = try? JSONSerialization.data(withJSONObject: dict),
           let status0 = try? JSONDecoder().decode(DaemonStatus.self, from: bumped0) {
            dict["forecast"] = forecastDict(ForecastEngine.nextTarget(status0, now: Date()))
        }
        guard let bumped = try? JSONSerialization.data(withJSONObject: dict),
              let status = try? JSONDecoder().decode(DaemonStatus.self, from: bumped) else { return nil }
        return (status, name)
    }

    /// The published-`forecast` JSON shape (`status.json.forecast`) for a computed
    /// Outcome. A demo transform that changes chain viability (e.g. breaking a login)
    /// must re-publish a coherent forecast rather than keep the fixture's static one.
    private static func forecastDict(_ outcome: ForecastEngine.Outcome) -> [String: Any] {
        switch outcome {
        case .switchTo(let name): return ["action": "switch", "to": name]
        case .off:                return ["action": "off", "to": NSNull()]
        case .none:               return ["action": "none", "to": NSNull()]
        }
    }

    /// Render a canonical CBAR-4 state (design §2) or a legacy liveness variant, and
    /// print the resolved state to stderr so the logic is verifiable without eyeballing
    /// the PNG. Canonical: `default` (inspection on active), `inspecting` (a non-active
    /// row inspected), `mid-switch` (pending), `daemon-dead` (frozen banner + dim),
    /// `tokens` (machine-wide token strip expanded, TOK-4).
    /// `config` opens the expanded Configure disclosure (§7). Legacy:
    /// `healthy`/`stale`/`schema3`/`skew`.
    @MainActor
    static func render(variant: String, to path: String, scale: CGFloat = 2, appearance: Appearance = .dark) {
        // Render under the requested system appearance so the PNG resembles the live
        // translucent menu-bar panel. `.environment(\.colorScheme, …)` alone only flips
        // SwiftUI-semantic colors; the NSColor-backed ones (windowBackgroundColor and
        // Theme's dynamic Latte/Mocha hues) resolve against the APP appearance, so we
        // set that here. Accessing `.shared` also instantiates NSApp if it's nil.
        NSApplication.shared.appearance = NSAppearance(named: appearance.nsName)

        // Dead/stale variants intentionally show an old timestamp; every other variant
        // is a LIVE state, so freshen `generated_at` to now for an honest "live" stamp.
        let staleVariants: Set<String> = ["daemon-dead", "dead", "stale", "schema3", "skew"]
        guard let rawData = Fixtures.statusJSONData() else {
            FileHandle.standardError.write(Data("snapshot: failed to load fixture\n".utf8))
            return
        }
        let data = staleVariants.contains(variant) ? rawData : fixtureFreshened(from: rawData)
        guard let mock = try? JSONDecoder().decode(DaemonStatus.self, from: data) else {
            FileHandle.standardError.write(Data("snapshot: failed to decode fixture\n".utf8))
            return
        }
        let nonActive = mock.profiles.first { !$0.active }?.name ?? mock.profiles.first?.name ?? ""
        // The machine-token strip (TOK-4) is only injected for the `tokens` variant,
        // so every other snapshot renders the panel exactly as before (strip absent).
        let tokens: MachineTokens? = variant == "tokens"
            ? Fixtures.tokensJSONData().flatMap { try? JSONDecoder().decode(MachineTokens.self, from: $0) }
            : nil
        let exhausted = fixtureExhausted(from: data)
        let broken = fixtureAuthBroken(from: data, active: false)
        let brokenActive = fixtureAuthBroken(from: data, active: true)

        // (status, liveness, inspected, phase, tab) per variant. Legacy variants pin
        // `.claude` (the pre-TABS-1 panel body) so their renders stay comparable;
        // the `tab-*` variants exercise the new pages.
        let (status, liveness, inspected, phase, tab): (DaemonStatus?, StatusModel.Liveness, String?, SwitchMachine.Phase, ProviderTab) = {
            switch variant {
            case "inspecting": return (mock, .ok, nonActive, .idle, .claude)
            case "tokens": return (mock, .ok, nil, .idle, .claude)
            case "config": return (mock, .ok, nil, .idle, .claude)
            case "remove-confirm": return (mock, .ok, nil, .idle, .claude)
            // Claude plans with no 5h limit (see `fixtureNoFiveHour`): the
            // account list, its chain editor, and the Overview card.
            case "no-5h": return (fixtureNoFiveHour(from: data) ?? mock, .ok, nil, .idle, .claude)
            case "no-5h-config": return (fixtureNoFiveHour(from: data) ?? mock, .ok, nil, .idle, .claude)
            case "no-5h-overview": return (fixtureNoFiveHour(from: data) ?? mock, .ok, nil, .idle, .overview)
            case "no-fable": return (fixtureWithoutFable(from: data) ?? mock, .ok, nil, .idle, .claude)
            case "spent": return (exhausted?.0 ?? mock, .ok, exhausted?.1 ?? nonActive, .idle, .claude)
            case "rename": return (mock, .ok, nonActive, .idle, .claude)
            case "reauth": return (broken?.0 ?? mock, .ok, broken?.1 ?? nonActive, .idle, .claude)
            // The ACTIVE account is the one broken — inspect it to prove the detail card
            // shows the reauth verb (not the "Active account" readout) for an active drop.
            case "reauth-active": return (brokenActive?.0 ?? mock, .ok, brokenActive?.1 ?? nonActive, .idle, .claude)
            case "mid-switch": return (mock, .ok, nonActive, .pending(target: nonActive), .claude)
            case "daemon-dead", "dead", "stale": return (mock, .stalled(since: "05:00"), nil, .idle, .claude)
            case "schema3": return (nil, .outOfDate(schema: 3), nil, .idle, .claude)
            case "skew": return (fixtureWithVersion("9.9.9", from: data) ?? mock, .ok, nil, .idle, .claude)
            // TABS-1 pages: the cross-harness glance, the codex management page
            // (inspection nil → resolves to the ACTIVE CODEX account), and the
            // first-run Codex empty-state door.
            case "tab-overview": return (mock, .ok, nil, .idle, .overview)
            case "tab-gemini": return (mock, .ok, nil, .idle, .gemini)
            case "gemini-default": return (nil, .down, nil, .idle, .gemini)
            case "tab-codex": return (mock, .ok, nil, .idle, .codex)
            case "codex-empty": return (fixtureWithoutCodex(from: data) ?? mock, .ok, nil, .idle, .codex)
            case "codex-limited": return (fixtureCodexLimited(from: data) ?? mock, .ok, nil, .idle, .codex)
            case "add-codex": return (mock, .ok, nil, .idle, .codex)
            case "codex-signing-in": return (mock, .ok, nil, .idle, .codex)
            // The codex chain editor: its rows carry no per-member threshold menu and
            // no last-resort flag, because clauth refuses both on a codex member.
            case "codex-config": return (mock, .ok, nil, .idle, .codex)
            // The use-a-reset confirm armed on the first codex row with a banked
            // reset, and the notice a used one leaves behind.
            // `reset-choose` is the row asking which of several to use.
            case "reset-confirm", "reset-choose", "reset-used": return (mock, .ok, nil, .idle, .codex)
            case "delete-confirm": return (mock, .ok, nil, .idle, .claude)
            case "codex-stale-server":
                return (fixtureWithStaleCodexServer(from: data) ?? mock, .ok, nil, .idle, .codex)
            // default / healthy: inspected=nil resolves to the ACTIVE account (the real
            // first-open path — StatusModel.inspected falls back to active), so this
            // renders the one card that carries the "pick another account above to
            // switch" hint without pinning a name.
            default: return (mock, .ok, nil, .idle, .claude)
            }
        }()
        let resolved: String
        switch liveness {
        case .ok: resolved = "ok"
        case .stalled(let s): resolved = "stalled(since: \(s)); daemonStalled=true"
        case .outOfDate(let n): resolved = "outOfDate(schema: \(n))"
        case .down: resolved = "down"
        }
        let model = StatusModel(
            preview: status, liveness: liveness, inspected: inspected, phase: phase,
            tokens: tokens, tab: tab)
        if variant == "tab-gemini" || variant == "tab-overview" {
            func bucket(_ window: String, _ left: Double, _ hours: Double?) -> AgyUsage.Bucket {
                let reset = hours.map { Date.now.addingTimeInterval($0 * 3600).ISO8601Format() }
                return .init(window: window, remainingFraction: left, resetTime: reset)
            }
            model.agy = AgyState(
                list: AgyProfiles(active: "default", profiles: ["default", "work"]),
                inspected: "work",
                readings: ["work": .init(usage: AgyUsage(groups: [
                    .init(name: "Gemini Models", buckets: [bucket("5h", 0.8, 2.5), bucket("weekly", 1, nil)]),
                    .init(name: "Claude and GPT Models", buckets: [bucket("5h", 0, 1.25), bucket("weekly", 0.25, 75)])
                ]), fetchedAt: Date())])
            model.agy.readings["default"] = .init(usage: AgyUsage(groups: [
                .init(name: "Gemini Models", buckets: [bucket("5h", 0.62, 3), bucket("weekly", 0.71, 28)])
            ]), fetchedAt: Date().addingTimeInterval(-42))
        }
        if variant == "gemini-default" {
            model.agy = AgyState(list: AgyProfiles(active: "default", profiles: ["default"]), inspected: "default")
        }
        if variant == "config" || variant == "codex-config" || variant == "no-5h-config" {
            model.showConfig = true
        }
        // Armed-member removal confirm (§7), asked for from the row menu: it
        // opens inside the first armed chain member's account row.
        if variant == "remove-confirm" {
            model.pendingRemoval = mock.profiles.first { $0.fallback?.armed == true }?.name
        }
        if variant == "rename" { model.renaming = nonActive }
        if variant == "delete-confirm" { model.pendingDelete = nonActive }
        // The codex add-account editor open on the Codex page (TABS-1) — pins the
        // two-row layout (field, then Cancel / Capture / Sign in) that keeps the
        // primary verb un-truncated at 420pt.
        if variant == "add-codex" { model.addingHarness = .codex }
        if variant == "codex-signing-in" {
            model.loginInFlight = LoginFlight(
                name: "ax-codex-xfx", mode: .browser,
                link: URL(string: "https://auth.openai.com/oauth/authorize?response_type=code"))
        }
        if variant == "reset-confirm" || variant == "reset-choose",
           let name = mock.profiles.first(where: StatusModel.offersUseReset)?.name
        {
            // A fixture listing, never a clauth spawn: two ready resets and a
            // used one. The confirm variant has the first chosen.
            let row = { (id: String, state: String, expires: String) in
                DaemonClient.LimitResetRow(
                    id: id, left: state == "ready" ? "1/1" : "0/1", state: state,
                    resets: "usage windows", expires: expires, label: "Full reset")
            }
            model.armReset(name, listing: [
                row("RateLimitResetCredit_0123456789abcdef0123456789abcdef", "ready", "2026-12-01 04:25"),
                row("RateLimitResetCredit_fedcba9876543210fedcba9876543210", "ready", "2026-12-02 06:54"),
                row("RateLimitResetCredit_00000000000000000000000000000000", "used", "2026-11-20 09:00"),
            ])
            if variant == "reset-confirm" {
                model.chooseReset("RateLimitResetCredit_0123456789abcdef0123456789abcdef")
            }
        }
        if variant == "reset-used" {
            // Set directly, not via `showNotice` — its auto-clear Task has no
            // business in a headless render.
            model.lastCommandNotice = "Used a usage-limit reset on 'codex-1': 2 window(s) reopened, 1 left."
        }
        let skewNote = model.versionSkew.map { " skew=\($0)" } ?? ""
        let phaseNote = phase == .idle ? "" : " phase=\(phase)"
        let inspectNote = inspected.map { " inspected=\($0)" } ?? ""
        FileHandle.standardError.write(
            Data("snapshot[\(variant)]: liveness=\(resolved) tab=\(tab.rawValue)\(inspectNote)\(phaseNote)\(skewNote)\n".utf8))

        let renderer = ImageRenderer(content: panelSurface(model: model, appearance: appearance))
        renderer.scale = scale
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("snapshot: render failed\n".utf8))
            return
        }
        try? png.write(to: URL(fileURLWithPath: path))
        FileHandle.standardError.write(Data("snapshot: wrote \(path)\n".utf8))
    }
}
