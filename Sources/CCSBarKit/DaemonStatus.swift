import Foundation

/// The single field we must read BEFORE a full decode: a schema-2 status.json
/// would fail the `DaemonStatus` decode below, and without this probe that failure
/// is indistinguishable from "no daemon" — sending the operator to debug launchd
/// instead of updating ccsbar (TECH-4 schema gate, #8/#29/#40).
struct SchemaProbe: Decodable, Sendable {
    let schema: Int
}

/// The NEWEST `status.json` schema this ccsbar build understands. A daemon that
/// bumps past it reads as an explicit "ccsbar out of date" state instead of a
/// silent blank panel.
///
/// Schema 2 (clauth `a37e81c9`) renamed `auth_status` `"expiring"` → `"expired"`
/// — the value always named a token already PAST expiry — and added `"unknown"`
/// for codex entries. ccsbar reads `auth_status` only as `== "broken"`, so both
/// read correctly here, and a schema-1 daemon is a strict subset of 2.
let supportedSchema = 2

/// Whether this build can read a feed of `schema`: anything up to the newest it
/// knows. Refusing only NEWER schemas is the rule clauth's own contract states
/// ("a reader can refuse a daemon newer than it knows"); the previous `!=`
/// gate also refused every OLDER one and blinded the panel the moment a daemon
/// bumped for a rename this build never read.
func readsSchema(_ schema: Int) -> Bool { schema <= supportedSchema }

/// Mirror of `~/.clauth/status.json` (schema 2; reads 1), written by `clauth daemon`.
/// See clauth's `src/daemon/status_json.rs` for the authoritative shape.
struct DaemonStatus: Codable, Sendable {
    let schema: Int
    let generatedAt: String
    let activeProfile: String?
    let wrapOff: Bool
    let refreshIntervalMs: Int
    /// Ordered fallback-chain member names (the auto-switch order).
    let fallbackChain: [String]
    let profiles: [ProfileStatus]
    /// The clauth binary version that wrote this file (TECH-8/TECH-11) — always
    /// present; drives the soft version-skew badge.
    let clauthVersion: String?
    /// The switch target the daemon accepted but hasn't applied yet, else nil
    /// (AUTH-2). Decoded for forward-compat / contract mirroring; not yet surfaced
    /// in the panel (the settle ladder already tracks in-flight truth via
    /// `activeProfile`). Wire into a "switching…" affordance if it earns one.
    let pendingSwitch: String?
    /// The last executed switch (TECH-8), for the "last switch" line, or nil.
    let lastSwitch: LastSwitch?
    /// The last drain skip/failure reason (TECH-6), or nil.
    let lastError: LastError?
    /// The daemon's OWN next-move forecast (clauth 81c00a2), computed by the same
    /// `fallback::next_target` walk the real switch decision runs — the single
    /// source of truth for every "would switch to X" string. `nil` on older
    /// daemons whose status.json predates the field (then the local
    /// `ForecastEngine` mirror answers instead — see `StatusModel.forecast`).
    let forecast: DaemonForecast?
    /// Whether the daemon's ACTIVE-side switch decision projects on burn rate
    /// (issue #8-b upstream) instead of the static threshold. Additive; `nil` on
    /// older daemons. A daemon new enough to report this also publishes
    /// `forecast`, so the burn-aware gap in the mirror never actually runs.
    let burnAware: Bool?
    /// The chain-wide weekly (7d) exhaustion line (percent) auto-switch gates on
    /// in BOTH walk directions (clauth `weekly_switch_threshold`, default 98).
    /// Additive; `nil` on older daemons → treat as 98 (`ChainEdit.defaultWeeklyLine`).
    let weeklySwitchThreshold: Double?
    /// The CODEX chain's own weekly line (clauth `codex_weekly_switch_threshold`).
    /// The two chains carry independent values in independent files — editing the
    /// line here writes both, but `codex-profiles.toml` is hand-editable, so the
    /// claude number is a guess about codex, not a reading of it. `nil` on a daemon
    /// that predates the key → fall back to the claude line, which is what that
    /// daemon's own edits kept it equal to. Read it through `weeklyLine(for:)`.
    let codexWeeklySwitchThreshold: Double?
    /// The codex active slot's profile name (INT-2) — independent of `activeProfile`
    /// (the claude slot). A codex profile and a claude profile can BOTH be active at
    /// once (per-slot truth), so this is a SECOND active pointer, not a replacement.
    /// `nil` on codex-less installs or older daemons.
    let activeCodexProfile: String?
    /// The codex auto-switch chain (INT-2) — same shape as `fallbackChain` but for the
    /// codex slot. Empty on codex-less installs / older daemons. Codex profiles are
    /// NEVER in `fallbackChain`; they live here only. Consumed by the Codex tab's
    /// chain rail + config editor (TABS-1).
    let codexFallbackChain: [String]
    /// Codex's shared app-server daemon (codex 0.157+) started before the
    /// operator's codex login last moved, so every task in it, a resumed one
    /// included, still spends the login it read at start. `nil` when there is
    /// no such daemon, and on daemons that predate the key.
    let codexAppServerStale: CodexAppServerStale?

    enum CodingKeys: String, CodingKey {
        case schema
        case generatedAt = "generated_at"
        case activeProfile = "active_profile"
        case wrapOff = "wrap_off"
        case refreshIntervalMs = "refresh_interval_ms"
        case fallbackChain = "fallback_chain"
        case profiles
        case clauthVersion = "clauth_version"
        case pendingSwitch = "pending_switch"
        case lastSwitch = "last_switch"
        case lastError = "last_error"
        case forecast
        case burnAware = "burn_aware"
        case weeklySwitchThreshold = "weekly_switch_threshold"
        case codexWeeklySwitchThreshold = "codex_weekly_switch_threshold"
        case activeCodexProfile = "active_codex_profile"
        case codexFallbackChain = "codex_fallback_chain"
        case codexAppServerStale = "codex_app_server_stale"
    }

    /// Decode additively — every field the daemon added after schema 1 is
    /// `decodeIfPresent` so an older daemon's status.json still decodes.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decode(Int.self, forKey: .schema)
        generatedAt = try c.decode(String.self, forKey: .generatedAt)
        activeProfile = try c.decodeIfPresent(String.self, forKey: .activeProfile)
        wrapOff = try c.decode(Bool.self, forKey: .wrapOff)
        refreshIntervalMs = try c.decode(Int.self, forKey: .refreshIntervalMs)
        fallbackChain = try c.decodeIfPresent([String].self, forKey: .fallbackChain) ?? []
        profiles = try c.decode([ProfileStatus].self, forKey: .profiles)
        clauthVersion = try c.decodeIfPresent(String.self, forKey: .clauthVersion)
        pendingSwitch = try c.decodeIfPresent(String.self, forKey: .pendingSwitch)
        lastSwitch = try c.decodeIfPresent(LastSwitch.self, forKey: .lastSwitch)
        lastError = try c.decodeIfPresent(LastError.self, forKey: .lastError)
        forecast = try c.decodeIfPresent(DaemonForecast.self, forKey: .forecast)
        burnAware = try c.decodeIfPresent(Bool.self, forKey: .burnAware)
        weeklySwitchThreshold = try c.decodeIfPresent(Double.self, forKey: .weeklySwitchThreshold)
        codexWeeklySwitchThreshold = try c.decodeIfPresent(
            Double.self, forKey: .codexWeeklySwitchThreshold)
        activeCodexProfile = try c.decodeIfPresent(String.self, forKey: .activeCodexProfile)
        codexFallbackChain = try c.decodeIfPresent([String].self, forKey: .codexFallbackChain) ?? []
        codexAppServerStale = try c.decodeIfPresent(
            CodexAppServerStale.self, forKey: .codexAppServerStale)
    }
}

/// clauth `codex_app_server_stale`: when the stale codex daemon started.
struct CodexAppServerStale: Codable, Sendable, Equatable {
    let startedAt: String
    enum CodingKeys: String, CodingKey { case startedAt = "started_at" }
}

/// Which agent harness a profile switches (TABS-1) — the Swift mirror of clauth's
/// per-profile `harness` field. Two independent active slots exist, one per case;
/// the daemon routes every socket command by the profile's own harness, so this
/// only has to pick WHICH published slot/chain to read, never how to route.
enum Harness: String, CaseIterable, Sendable {
    case claude, codex
}

extension DaemonStatus {
    /// The published active slot for a harness: `active_profile` (claude) or
    /// `active_codex_profile` (codex). The harness-aware switch confirm observes
    /// THIS — watching `activeProfile` for a codex switch would never confirm.
    func activeName(for harness: Harness) -> String? {
        harness == .codex ? activeCodexProfile : activeProfile
    }

    /// The harness's auto-switch chain — `fallback_chain` or `codex_fallback_chain`.
    /// Chains are per-harness by construction daemon-side (a codex `fallback_add`
    /// joins the codex chain), so membership never overlaps.
    func chain(for harness: Harness) -> [String] {
        harness == .codex ? codexFallbackChain : fallbackChain
    }

    /// The weekly (7d) line the harness's chain actually walks on. Codex reads its
    /// own published value; a daemon too old to publish one has kept the two equal
    /// through its own edits, so the claude line is the honest fallback there.
    func weeklyLine(for harness: Harness) -> Double {
        let published = harness == .codex
            ? (codexWeeklySwitchThreshold ?? weeklySwitchThreshold)
            : weeklySwitchThreshold
        return published ?? ChainEdit.defaultWeeklyLine
    }

    /// The weekly line THIS member's aggregate 7d window is judged at — clauth
    /// `fallback::member_weekly_line`: its own `weekly_threshold` override, else
    /// the harness's chain-wide line, and the 100% hard cap when its weekly gate
    /// is off. Codex members carry no override (clauth refuses one), so they
    /// read the codex chain line; a non-member reads the chain line too.
    func memberWeeklyLine(_ p: ProfileStatus) -> Double {
        let chainLine = weeklyLine(for: p.harnessKind)
        guard !p.isCodex, let fb = p.fallback else { return chainLine }
        if !fb.checkWeekly { return 100 }
        return fb.weeklyThreshold ?? chainLine
    }

    /// Membership across BOTH harness chains — the settle-ladder predicate for
    /// chain edits (the daemon routes an edit into the profile's own harness's
    /// chain; names never overlap across the two, so the union is exact).
    func inAnyChain(_ name: String) -> Bool {
        fallbackChain.contains(name) || codexFallbackChain.contains(name)
    }
}

extension ProfileStatus {
    /// The profile's harness as the typed enum (`harness` is the raw wire string).
    var harnessKind: Harness { isCodex ? .codex : .claude }
}

/// The daemon's published next-move forecast, mirrored from `status.json.forecast`
/// (clauth 81c00a2). `action` is `"switch"` (with `to`), `"off"` (wrap-off would
/// halt every account), or `"none"` (nothing viable / no chain).
struct DaemonForecast: Codable, Sendable, Equatable {
    let action: String
    let to: String?

    /// Map the published forecast onto the UI's forecast enum. An unknown action
    /// — or a `"switch"` with a null `to` — reads as `.none` rather than throwing,
    /// so a future action variant degrades to "no rotation target".
    var outcome: ForecastEngine.Outcome {
        switch action {
        case "switch": return to.map(ForecastEngine.Outcome.switchTo) ?? .none
        case "off": return .off
        default: return .none
        }
    }
}

/// The last executed switch, mirrored from `status.json.last_switch` (TECH-8).
struct LastSwitch: Codable, Sendable, Equatable {
    let from: String?
    let to: String?
    let at: String
    /// `"user"` (socket tap), `"scheduler"` (auto), or `"wrap_off"`.
    let trigger: String
}

/// The last drain skip/failure reason, mirrored from `status.json.last_error` (TECH-6).
struct LastError: Codable, Sendable, Equatable {
    let at: String
    let message: String
}

struct ProfileStatus: Codable, Sendable, Identifiable {
    var id: String { name }
    let name: String
    let active: Bool
    let provider: String
    let baseUrl: String?
    let tier: String?
    let hasLiveSession: Bool
    let fetchStatus: String?
    let fetchedAt: String?
    let nextRefreshAt: String?
    let autoStart: Bool
    let bellThreshold: Double?
    let fallback: FallbackInfo?
    let windows: [UsageWindow]
    let thirdParty: ThirdPartyInfo?
    /// AUTH-2 per-profile auth status: "ok" | "expired" | "broken" | "unknown"
    /// (schema 1 spelled `expired` as "expiring"); absent = ok. Read only as
    /// `== "broken"` below, which is why the schema-2 rename changes nothing here.
    /// (older daemons). Drives the forecast engine's auth-broken skip (AUTH-1) and
    /// the red auth badge — a revoked login must never be a rotation target.
    let authStatus: String?
    /// CAP-3: the account email this profile's stored login belongs to (the
    /// identity anchor's readable half, backfilled by the daemon's /profile
    /// fetch). Absent on older daemons or before the first backfill. Shown so
    /// a wrong-account capture is visible at a glance — the 2026-07-12
    /// double-poll incident was invisible precisely because nothing displayed
    /// WHICH account each profile held.
    let accountEmail: String?
    /// INT-2: which harness this profile belongs to — `"codex"` for a codex profile,
    /// else `"claude"`/absent (default). Distinguishes the two independent active
    /// slots so two simultaneously-`active` rows read as two slots, not a bug.
    let harness: String?
    /// INT-2 (codex-only): when the stored codex login was last captured/adopted
    /// (ISO-8601). A CREDENTIAL age — distinct from usage freshness (`fetchedAt`) and
    /// window resets. `nil` for claude profiles / older daemons.
    let codexSnapshotAt: String?
    /// INT-2 (codex-only): codex's OWN limiter verdict on the last request —
    /// `"primary"` (5h window) or `"secondary"` (7d window) rejected it, or (the
    /// backend's 2026-09 spelling) a bare reason such as `"rate_limit_reached"`
    /// that names no window. `nil` when not rate-limited, for claude profiles,
    /// or older daemons.
    let codexRateLimitReached: String?
    /// Codex-only: banked "reset credits" the account can spend to reopen a
    /// spent window early (`rate_limit_reset_credits.available_count` on the
    /// same usage body the verdict rides). `nil` for claude profiles, older
    /// daemons, and until the daemon's first poll has carried a count — nil
    /// says nothing, and is never rendered as "0 banked". Spent through
    /// `clauth limit-reset <name> <id>` — the row menu's "Use a usage-limit
    /// reset…" lists them and spawns it for the one confirmed — or the Codex
    /// app's "Reset usage"; the daemon only reads it.
    let codexResetCredits: Int?
    /// Codex-only: when the paid plan period ends (RFC-3339), from the login's
    /// id_token. The daemon publishes it only while it lies ahead (a past date
    /// is a renewal the token has not caught up with); nil otherwise, for
    /// claude rows, free plans, and older daemons.
    let codexPlanUntil: String?
    /// Codex-only: `codexPlanUntil` was rolled forward from a stale period
    /// (OpenAI re-checks the subscription only at a fresh login) rather than
    /// read. Rendered with a `~`. False for older daemons.
    let codexPlanUntilEstimated: Bool
    /// CLA-ROLL: this profile's session-token sidecar holds a rolling bearer
    /// the daemon re-stamps from the usage chain — its hours-scale expiry is
    /// routine maintenance while true, a dying credential while false. Keys
    /// the token line's rolling rendering. Decoded from `rolling_token`
    /// (clauth ≥ the #59 rename) FALLING BACK to `session_feed` (the fork's
    /// pre-rename spelling), so ccsbar reads correctly on either side of the
    /// daemon upgrade — no same-window coordination between the two repos.
    /// Absent on older daemons (= false).
    let rollingToken: Bool
    /// The last usage read says this Claude plan has NO 5-hour limit (clauth
    /// `no_five_hour_limit`; the top plan, `default_claude_max_20x`, lost it in
    /// 2026-11 and auto-switch now leaves it on the weekly lines). Keys the
    /// CONTROLS only — whether the per-member 5h threshold is inert — so a 5h
    /// window that is merely missing for a tick on a plan that has the limit
    /// never loses its knob. Rendering reads `weeklyHero`, which also infers the
    /// shape from the windows. Absent on older daemons (= false).
    let noFiveHourLimit: Bool

    enum CodingKeys: String, CodingKey {
        case name, active, provider, tier, fallback, windows, harness
        case authStatus = "auth_status"
        case accountEmail = "account_email"
        case baseUrl = "base_url"
        case hasLiveSession = "has_live_session"
        case fetchStatus = "fetch_status"
        case fetchedAt = "fetched_at"
        case nextRefreshAt = "next_refresh_at"
        case autoStart = "auto_start"
        case bellThreshold = "bell_threshold"
        case thirdParty = "third_party"
        case codexSnapshotAt = "codex_snapshot_at"
        case codexRateLimitReached = "codex_rate_limit_reached"
        case codexResetCredits = "codex_reset_credits"
        case codexPlanUntil = "codex_plan_until"
        case codexPlanUntilEstimated = "codex_plan_until_estimated"
        case rollingToken = "rolling_token"
        case noFiveHourLimit = "no_five_hour_limit"
    }

    /// The pre-rename spelling, decode-only — kept OUT of `CodingKeys` so the
    /// synthesized `encode` (snapshot fixtures) writes only the current key.
    private enum LegacyKeys: String, CodingKey {
        case sessionFeed = "session_feed"
    }

    /// Lenient decode (TECH-4): only `name` + `active` are load-bearing; every
    /// other field falls back to a benign default so a missing/renamed non-critical
    /// field in an additive-era status.json can't throw and blank the whole panel.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? "anthropic"
        baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl)
        tier = try c.decodeIfPresent(String.self, forKey: .tier)
        hasLiveSession = try c.decodeIfPresent(Bool.self, forKey: .hasLiveSession) ?? false
        fetchStatus = try c.decodeIfPresent(String.self, forKey: .fetchStatus)
        fetchedAt = try c.decodeIfPresent(String.self, forKey: .fetchedAt)
        nextRefreshAt = try c.decodeIfPresent(String.self, forKey: .nextRefreshAt)
        autoStart = try c.decodeIfPresent(Bool.self, forKey: .autoStart) ?? false
        bellThreshold = try c.decodeIfPresent(Double.self, forKey: .bellThreshold)
        fallback = try c.decodeIfPresent(FallbackInfo.self, forKey: .fallback)
        windows = try c.decodeIfPresent([UsageWindow].self, forKey: .windows) ?? []
        thirdParty = try c.decodeIfPresent(ThirdPartyInfo.self, forKey: .thirdParty)
        authStatus = try c.decodeIfPresent(String.self, forKey: .authStatus)
        accountEmail = try c.decodeIfPresent(String.self, forKey: .accountEmail)
        harness = try c.decodeIfPresent(String.self, forKey: .harness)
        codexSnapshotAt = try c.decodeIfPresent(String.self, forKey: .codexSnapshotAt)
        codexRateLimitReached = try c.decodeIfPresent(String.self, forKey: .codexRateLimitReached)
        codexResetCredits = try c.decodeIfPresent(Int.self, forKey: .codexResetCredits)
        codexPlanUntil = try c.decodeIfPresent(String.self, forKey: .codexPlanUntil)
        codexPlanUntilEstimated =
            try c.decodeIfPresent(Bool.self, forKey: .codexPlanUntilEstimated) ?? false
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        rollingToken = try c.decodeIfPresent(Bool.self, forKey: .rollingToken)
            ?? legacy.decodeIfPresent(Bool.self, forKey: .sessionFeed)
            ?? false
        noFiveHourLimit = try c.decodeIfPresent(Bool.self, forKey: .noFiveHourLimit) ?? false
    }

    /// The window with the given label (`"5h"`, `"7d"`, `"7d fable"`), or nil.
    func window(_ label: String) -> UsageWindow? { windows.first { $0.label == label } }

    /// The 5-hour window — the one that actually throttles a session.
    var fiveHour: UsageWindow? { window("5h") }
    var fiveHourPct: Double { fiveHour?.utilizationPct ?? 0 }

    /// The 7-day rolling window (weekly limit). `"7d"` is a clauth compile-time
    /// constant, so an exact match is safe.
    var sevenDay: UsageWindow? { window("7d") }

    /// The 7-day Fable-model window (fable weekly limit). Matched leniently: clauth
    /// derives this label from the server's model display name
    /// (`"7d " + display_name.lowercased()`), so it can be `"7d fable"`,
    /// `"7d fable 5"`, etc. Key on the `"7d …fable…"` shape, not an exact string.
    var fableWeek: UsageWindow? {
        windows.first { $0.label.hasPrefix("7d ") && $0.label.lowercased().contains("fable") }
    }

    /// INT-2: a codex-harness profile (the codex active slot's truth). A codex row
    /// and a claude row can both be `active` at once — this tells them apart.
    var isCodex: Bool { harness == "codex" }

    /// The profile's representative window: the short/session (5h) window when
    /// present, else the weekly. Codex ships weekly-ONLY as of 2026-07 (OpenAI
    /// temporarily dropped the 5h limit; the daemon routes windows by their own
    /// duration), and Claude's top plan followed in 2026-11 (`weeklyHero`), so
    /// surfaces that summarize one number — the tab underline, the Overview
    /// card, VoiceOver — read this instead of assuming a 5h window exists.
    var heroWindow: UsageWindow? { fiveHour ?? sevenDay }
    var heroPct: Double { heroWindow?.utilizationPct ?? 0 }

    /// A Claude account whose weekly window is its hero — the plan has no 5h
    /// limit (the daemon says so), or the read carries a weekly window and no
    /// 5h one (the honest fallback before a daemon that publishes the flag, and
    /// the same shape codex rows already render). The row draws ONE weekly bar
    /// instead of a phantom `5h 0%`, and every sentence quoting a leave-at
    /// figure quotes the weekly line. Codex and third-party rows are not this:
    /// they have their own paths.
    var weeklyHero: Bool {
        guard provider == "anthropic", !isCodex else { return false }
        return noFiveHourLimit || (fiveHour == nil && sevenDay != nil)
    }

    /// Is this profile a member of the fallback chain?
    var inChain: Bool { fallback != nil }

    /// Freshness cue: numbers are trustworthy only on a live ("Fresh") read.
    var isStale: Bool { fetchStatus != nil && fetchStatus != "Fresh" }

    /// AUTH-1: a revoked/dead login the daemon must never rotate into (forecast
    /// engine skips it like an exhausted member).
    var authBroken: Bool { authStatus == "broken" }

    /// A cancelled or lapsed plan: the claude side labels a canceled
    /// subscription's tier `"canceled"` (the /profile `subscription_status`),
    /// and a codex account whose plan lapsed reads tier `"free"`. Either way
    /// the account is not a useful switch target, so the ACCOUNTS list folds
    /// it into the collapsed inactive group (never the ACTIVE account — that
    /// exclusion is the view's, since active-ness is about what you're running
    /// on, not what the plan is worth).
    var planInactive: Bool {
        guard let tier else { return false }
        let t = tier.lowercased()
        return t == "canceled" || t == "cancelled" || t == "free"
    }
}

struct FallbackInfo: Codable, Sendable {
    let position: Int
    let threshold: Double
    let armed: Bool
    /// The exclusive last-resort mark (clauth 81c00a2): the walk's sink pass
    /// accepts this member even while exhausted. Additive — absent on older
    /// daemons, decoded as `false`. Drives `ForecastEngine`'s pass 2 in the
    /// fallback (no-published-forecast) path.
    let lastResort: Bool
    /// SCW-2 per-account usage gates (clauth `check_weekly`/`check_scoped`):
    /// whether auto-switching checks this member's aggregate weekly line /
    /// per-model weekly windows. Additive — absent on older daemons, decoded
    /// as the clauth default (ON).
    let checkWeekly: Bool
    let checkScoped: Bool
    /// WKO per-account weekly-line override; `nil` = follows the chain-wide
    /// `weeklySwitchThreshold`.
    let weeklyThreshold: Double?

    enum CodingKeys: String, CodingKey {
        case position, threshold, armed
        case lastResort = "last_resort"
        case checkWeekly = "check_weekly"
        case checkScoped = "check_scoped"
        case weeklyThreshold = "weekly_threshold"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        position = try c.decode(Int.self, forKey: .position)
        threshold = try c.decode(Double.self, forKey: .threshold)
        armed = try c.decode(Bool.self, forKey: .armed)
        lastResort = try c.decodeIfPresent(Bool.self, forKey: .lastResort) ?? false
        checkWeekly = try c.decodeIfPresent(Bool.self, forKey: .checkWeekly) ?? true
        checkScoped = try c.decodeIfPresent(Bool.self, forKey: .checkScoped) ?? true
        weeklyThreshold = try c.decodeIfPresent(Double.self, forKey: .weeklyThreshold)
    }
}

struct UsageWindow: Codable, Sendable, Identifiable {
    var id: String { label }
    let label: String
    let utilizationPct: Double
    let resetsAt: String?

    enum CodingKeys: String, CodingKey {
        case label
        case utilizationPct = "utilization_pct"
        case resetsAt = "resets_at"
    }
}

struct ThirdPartyInfo: Codable, Sendable {
    let available: Bool
}
