# ccsbar — Claude Code Switcher Bar

A native macOS menu-bar companion for [clauth](https://github.com/xingfanxia/clauth)
— glance at every Claude Code account's 5-hour usage, see what auto-switch will do
next, and switch deliberately when you want to, without opening the TUI.

The panel is **inspect-first** ("Preflight"): a single click on any account
**inspects** it (pure view state, zero daemon traffic) — browse freely — while
switching is a distinct verb in the detail card, guarded so a Keychain rewrite
can't silently strand a live Claude session.

ccsbar is a thin UI over clauth's daemon: it reads `~/.clauth/status.json`
(written every tick by `clauth daemon`) for display and drives
`~/.clauth/clauthd.sock` (with a `clauth <name>` shell fallback) to switch. It
owns no credentials and runs no network of its own.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/panel-healthy-dark-3x.png" />
    <img src="docs/media/panel-healthy-light-3x.png" width="420" alt="ccsbar panel — forecast strip, usage bars, chain rail" />
  </picture>
</p>

The panel, top to bottom: the **forecast strip** ("Watching account-1 — would
switch to account-2 at 95%"), the **account list** with live 5h / 7d / Fable
bars, the **detail card** for the inspected account, and the **chain rail**
showing the ordered fallback. A Claude plan with no 5-hour limit (the top plan
since 2026-11, which clauth labels *Ultra*) draws its weekly window as the main
bar instead, ticked at the weekly line auto-switch leaves it at, and its chain
row states that line in place of the 5h threshold menu — the same shape codex
rows have had since OpenAI dropped its 5h window. Three states it has a loud, fixed home for —
each shown in both dark and light:

| | Healthy | Login dropped | Window spent |
|---|---|---|---|
| **Dark** | ![healthy dark](docs/media/panel-healthy-dark.png) | ![reauth dark](docs/media/panel-reauth-dark.png) | ![spent dark](docs/media/panel-spent-dark.png) |
| **Light** | ![healthy light](docs/media/panel-healthy-light.png) | ![reauth light](docs/media/panel-reauth-light.png) | ![spent light](docs/media/panel-spent-light.png) |

### The provider pages

Use **⌘1–⌘4** for Overview, Claude, Codex and Gemini. **Overview** shows
the active Claude, Codex and Gemini accounts with their usage windows when available. The **Claude** page
is the full panel above; the **Codex** page brings codex account management to
parity — switch (confirmed against the codex active slot), refresh, rename,
re-authenticate (browser PKCE) or **re-capture** the login codex currently
holds, plus the codex fallback chain with its own rail and editor. Adding a
codex account offers both doors: *Capture current login* (instant — copies
`~/.codex/auth.json` via `clauth login <name> --codex --new`) and *Sign in…*
(browser PKCE, `--codex --browser --new`).

The page also carries the **Proxy mode** switch: on, new `codex` sessions route
through clauth's local proxy (`:4517`), which injects the account per request —
switches apply to running sessions instantly and a rate-limited request rotates
to the next account and replays; off, codex talks to OpenAI directly and a
switch lands at the next codex start.

When the active codex account is rate-limited the page opens with a **limit
card**: which window is spent (named from the daemon's own percentages when
OpenAI's verdict no longer names one), when it resets, and — new with clauth's
`codex_reset_credits` — how many **free rate-limit resets** OpenAI has banked
for that account. Every codex row with one carries a reset badge, and
right-clicking it offers **Use a usage-limit reset… (N left)**: ccsbar lists
the account's resets (`clauth limit-reset <name> --list`, nothing spent); when
several can be used the row asks which (label · what it resets · expiry), then
a confirm opens inside that account's row naming the one reset and the current
usage (delete and remove-from-chain confirm the same way, in the row that
asked), and only then ccsbar spawns `clauth limit-reset <name> <id> --yes` and
shows clauth's own summary (windows reopened, resets left).

**Gemini** manages Antigravity CLI through an agy-enabled clauth. Named
profiles require agy 1.5.32 or later. ccsbar reads quota at launch and every
two minutes. The menu-bar sparkle shows the Gemini model group's weekly
percentage, falling back to 5h when no weekly window exists. The tab bar
shows the active account's 5h window first. Both follow **Count what's left**.
The **Active, not pool** option limits the menu-bar reading to the selected
profile. Otherwise it averages the available Gemini profiles.

Click a name to inspect all its model groups and reset times. Recent readings
stay visible while refreshing. **Refresh usage** requests a new reading.
The Gemini tab works without the daemon and has no fallback chain.

**Add Gemini account…** opens a browser sign-in for a new profile
(`clauth login <name> --agy --new`). Only **Switch to this account** changes
the selection for future `clauth agy` sessions. Plain `agy` always uses the
native `default` profile. Sign in there with `agy login` in Terminal.

| | Overview | Codex | Codex, rate-limited |
|---|---|---|---|
| **Dark** | ![overview dark](docs/media/panel-tab-overview-dark.png) | ![codex dark](docs/media/panel-tab-codex-dark.png) | ![codex limited dark](docs/media/panel-codex-limited-dark.png) |
| **Light** | ![overview light](docs/media/panel-tab-overview-light.png) | ![codex light](docs/media/panel-tab-codex-light.png) | ![codex limited light](docs/media/panel-codex-limited-light.png) |

### What ccsbar is a window into

The whole point is what `clauth daemon` does underneath: when the active
account's 5-hour window fills, it rewrites **one macOS Keychain item** and the
next request from your running `claude` session quietly authenticates as the
next account — no restart, no re-login.

<p align="center">
  <img src="docs/media/hot-swap.gif" width="640" alt="hot-swap animation — the daemon rewrites one Keychain item under a live session" />
</p>

<p align="center">
  <img src="docs/media/infographic-hotswap.jpg" width="640" alt="how the Keychain hot-swap works" />
</p>

ccsbar exists to make that invisible move **visible and deliberate** — it
forecasts the next switch before it fires, flashes "⇄ rotated to X" when it does,
and lets you switch by hand when you want to. The full story:
[I Taught My Claude Accounts to Rotate Themselves](https://blog.ax0x.ai/hot-swapping-claude-logins).

## Requirements

- macOS 14+ (Sonoma), Swift 6 toolchain (Xcode 16+).
- `clauth` installed and the daemon running:
  ```sh
  # from the clauth repo
  dist/macos/daemon-install.sh      # LaunchAgent (runs at login), or:
  clauth daemon                     # foreground, for a quick try
  ```
  ccsbar reads the daemon's liveness distinctly: if the daemon was never
  started (no `status.json`), the menu shows **"clauth daemon not running"**; if
  it wrote the file and then died, the panel keeps the last data under a loud
  **"Daemon stalled — data from HH:MM"** banner (so a frozen % never reads as
  current) and the menu-bar glyph dims; if the daemon's `status.json` schema is
  newer than this build understands, it shows **"ccsbar out of date"** rather
  than a misleading "not running".

## Run (development)

```sh
swift run          # launches as a menu-bar accessory (no Dock icon)
```

The menu-bar title shows the **whole fleet**: each harness's brand glyph followed
by how much of that harness's account pool is spent — the mean over its countable
accounts of their **weekly** window (the 5h one stands in only where there is no
weekly). The week is what a decision to start something long turns on, and it is
the only window codex publishes, so both harnesses read on one axis. Scoped
per-model windows, broken logins and lapsed plans are left out, and a harness with
nothing countable draws no figure rather than 0%. Four checkboxes in the panel's
OPTIONS grid, two to a row: read each harness's **active account** instead of its
pool, **count what is left** instead of what is spent (this one governs the account
rows too, bar and number together), draw a **bar** beside each number (those three
off by default), and show the **disarmed warning** — a `bolt.slash` after the
figures when no chain will rotate — which is on by default and can be switched off when that
state is one you have decided to live with.
Exceptional states replace the pool entirely with the state's own glyph and text:
a switch-in-flight ellipsis, a rotation glyph, a `bolt.slash` when auto-switch is
disarmed, or a warning triangle + frozen age when the daemon dies (the % is
withheld rather than shown stale).

The label is composited into ONE template `NSImage` rather than assembled from
SwiftUI views. `MenuBarExtra` reduces its label to the status item's image and
silently drops siblings — it ate the bars once and one of the two harness groups
once, both times from a build whose tests were green. Clicking it opens a
translucent SwiftUI panel (`MenuBarExtra(.window)`, matching CodexBar's look), laid
out top to bottom as **tokens strip → status strip → account list → detail card →
chain rail → actions**:

- a **tokens strip** (when the daemon publishes `~/.clauth/tokens.json`) — machine-wide
  Claude Code token spend across ALL accounts, collapsed to one line ("Tokens today
  577M · $12.40"); hover expands a today/week/month/lifetime table plus top models.
  Counts are **cache-inclusive** so they track the dollar figure beside them (cost
  always prices cache tokens), with a `+` on any window whose buckets undercount —
  the same floor idiom as `$X+`.
- a **status strip** — the single place exceptional truth appears, priority-ordered:
  a dead-daemon banner (with a one-click **Start daemon**) > the switch lifecycle
  (arm / switching… / switched / failed) > a wrap-off "all off, resumes when a
  window resets" card > a zero-armed "auto-switch is idle" warning > otherwise the
  **forecast sentence** ("Watching account-1 — would switch to account-2 at 95% · now 42%"),
  the daemon's own published chain-walk forecast.
- the **account list** — one row per account in **file order (rows never reorder)**;
  single click **inspects**. Each row leads with a full-width 5h bar carrying a tick
  at that account's own auto-switch threshold, then half-width 7d / Fable bars, plus
  badges (a sapphire "⚡ watching" chip when armed, a danger "spent"/"week spent"/"5h
  spent" pill with a muted name when a window is at its cap, a last-resort flag,
  in-use, login-expired). Third-party api-key accounts show an availability dot instead
  of %-bars.
- the **detail card** for the inspected account — only what its row cannot say: the
  session-token horizon, a live isolated session, a third-party host, a
  forecast-driven chain-membership line, and **the one switch surface**: a
  **"Log in again"** browser-reauth verb for an account whose OAuth login dropped
  (see below), or a **Switch** verb. An active, healthy account gets no verb, and when
  it has nothing unique to report the card renders nothing at all — the panel opens
  with the active account inspected, so a full card there was a second rendering of
  the row already highlighted above it. If the active
  account has a live Claude session, the first click **arms** ("Confirm — live session
  on …") and a second within 5s fires; with the daemon down it becomes "Switch via
  CLI", confirmed by exit code.
- the **chain rail** — the ordered fallback chain as chips joined by arrows, the armed
  member glowing in sapphire, plus the "when spent" outcome. **Edit** opens the
  inline Configure disclosure.
- **actions** — Refresh usage, Start at login, Quit (the daemon keeps running).

**Two config surfaces, no Settings window:** a native **right-click context menu** on
every row (switch / refresh / use a codex usage-limit reset / re-authenticate / rename /
add–remove / move / "Leave chain at ▸" preset submenu / last-resort toggle / copy name)
for fast edits, and the inline **Configure**
disclosure as the canonical editor (per-account threshold, last-resort flag, reorder, add/remove, and the
wrap-off
setting as a plain-language radio). Removing an armed member asks first. Both drive the
daemon's control socket (`clauthd.sock`), so a running `clauth daemon` is required to
edit (display works off `status.json` alone).

**Dropped-login recovery (AUTH-3):** OAuth logins sometimes drop silently. The daemon
flags such an account `auth_broken` in `status.json` the moment a token refresh fails
with a dead refresh token, and ccsbar surfaces it — a **login-expired** badge on the
row and, in the detail card, a **"Log in again"** verb that spawns `clauth login <name>`
(a self-contained browser OAuth sign-in that mints fresh tokens and clears the flag). It
runs the same whether the daemon is up or down, so a dropped login is recoverable without
leaving the panel. The same launcher powers **"⊕ Add account…"** at the bottom of the
account list: type a new profile name (validated live against clauth's naming rules) and
sign a brand-new account in from the menu bar — spawned as `clauth login --new <name>`,
so an out-of-band name collision is refused by clauth itself rather than silently
re-authenticating an existing account. A top-of-panel banner shows either sign-in is in
flight ("finish in your
browser"). The context menu also offers **Re-authenticate (browser)** for any OAuth
account proactively, not only a broken one. Third-party api-key accounts have no login to
renew, so the reauth affordances are hidden for them.

## Build a real app

```sh
Scripts/package_app.sh        # → build/ccsbar.app (LSUIElement, ad-hoc signed)
open build/ccsbar.app      # run it, or:
cp -R build/ccsbar.app /Applications/   # install it
```

**Autostart:** on first launch the app registers itself as a login item via
`SMAppService`, so the panel comes back after a reboot (the daemon already does,
via its LaunchAgent). Toggle it off any time with **Start at login** in the panel
— no manual System Settings step. A single-instance guard means launching a
second copy just bows out, and the running one keeps its single menu-bar item.

## Status

Implemented (the CBAR-4 "Preflight" redesign):

- **SwiftUI `MenuBarExtra(.window)`** translucent panel (matching CodexBar),
  light/dark aware — replaces the earlier `NSMenu` + block-character (█░) bars.
- **Menu-bar fleet label** — a brand glyph + weekly pool figure per harness,
  composited into one template image (`MenuBarExtra` drops sibling views). Optional
  bars, a used/remaining flip, a pool/active-account flip, and a switch for the
  disarmed mark. Exceptional rungs keep their own glyph and text, all state in
  the SF Symbol shape (never color, which the menu bar flattens): near-threshold
  dot, switch-in-flight ellipsis, rotation glyph, `bolt.slash` when disarmed, and a
  warning triangle + frozen age (% withheld) when the daemon dies.
- **Inspect-first account list** — file-order rows (never reorder); single click
  inspects (zero daemon traffic). 5h-dominant row anatomy: full-width 5h bar with an
  in-track threshold tick, half-width 7d / Fable bars, and badges ("⚡ watching" when
  armed / "spent" pill + muted name when a window is capped / last-resort flag / in-use /
  login-expired). Third-party accounts show an availability dot.
- **Detail card + one switch verb** — what the account's row cannot say (token
  horizon, live session, third-party host, a forecast-driven chain line) and a
  deliberate Switch with the **live-session arm-confirm** guard and a **CLI
  fallback** (confirmed by exit code) when the daemon is down. Nothing the row
  already shows, and nothing at all for an active account with no verb to offer.
- **Dropped-login recovery (AUTH-3)** — an `auth_broken` account (the daemon flags it
  when a token refresh hits a dead refresh token) gets a **"Log in again"** browser-reauth
  verb instead of a dead-end hint; it spawns `clauth login <name>` (works daemon-up or
  -down), guarded so only one sign-in runs at a time, with a global in-flight banner. The
  context menu offers proactive **Re-authenticate (browser)** for any OAuth account.
- **Truthfulness engines** (pure, unit-tested): a **forecast** that renders the
  daemon's OWN published next-move (`status.json.forecast`, clauth 81c00a2+) as the
  source of truth, with the line-pinned `fallback.rs` chain-walk **mirror** kept only
  as a fallback for older daemons (fixture-tested — never a naive position+1),
  a graded **liveness ladder** (live < 5s / syncing < 15s / dead) on the 1s write
  cadence, a **switch state machine** (arm / pending / confirmed / failed), and the
  **menu-bar label ladder** — plus a **rotation heartbeat** that flashes "rotated to
  X" when auto-switch fires unattended.
- **Two config surfaces** — a native right-click context menu on every row, and the
  inline **Configure** disclosure (per-account threshold, an independent last-resort
  flag, reorder, add/remove, and a
  plain-language wrap-off radio; armed-member removal asks first). Both drive the
  daemon's config socket, with an "Applying…" shimmer and loud revert-on-rejection.
- **Rename a profile** — the context-menu **"Rename…"** opens an inline editor (a
  TextField with live validation mirroring the daemon's name rule); a valid name drives
  the `rename` socket command, which renames the profile dir + every reference and
  re-links the credential mirror if it's the active account (so a live session follows
  the rename). An invalid/taken name surfaces a loud error and never fires the socket.
- **Delete an account** — the context-menu **"Delete account…"** arms a danger-tinted
  confirm banner whose copy names every consequence (stored credentials go with the
  profile; an ACTIVE account's live login is cleared; a chain member leaves the chain),
  then spawns `clauth delete <name> --yes` — CLI-only and never `--force`, so a live
  `clauth start` session keeps refusing it and clauth's own refusal lands in the error
  banner verbatim.
- **Use a codex usage-limit reset** — on a codex row with a banked reset, the
  context-menu **"Use a usage-limit reset… (N left)"** runs `clauth limit-reset <name>
  --list` (spends nothing). Only rows clauth's STATE reads `ready` with a whole id are
  offered: one goes straight to the row's confirm, several are offered in the row to
  choose from, none (or a failed listing) lands clauth's own words in the error banner.
  The confirm names the reset (label, what it resets, expiry), the current 5h/weekly
  usage, and that a used reset can't be returned; then ccsbar spawns `clauth
  limit-reset <name> <id> --yes` with that id — CLI-only, so it works with the daemon
  down. Success shows clauth's summary and re-polls the account; a refusal ("no longer
  available") lands in the error banner.
- **Inactive plans collapse** — accounts on a cancelled subscription (tier
  `canceled`) or a lapsed codex plan (tier `free`) fold into a quiet
  "N inactive accounts" disclosure at the foot of the list instead of taking a full
  row each; the active account never collapses whatever its plan reads, and the
  expansion choice persists.
- **Machine-wide tokens strip (TOK-4/TOK-6)** — `~/.clauth/tokens.json` rendered as a
  hover-expanding spend summary; cache-inclusive counts with `+` floor markers, own
  schema gate + additive decode so a version gap hides the strip instead of crashing.
- **Distinct daemon-liveness states** — never-started (empty state) vs frozen (dead
  banner over dimmed last-known data, % withheld) vs schema-too-new (out-of-date).
- Runs as an accessory app (no Dock icon); packaged as an ad-hoc-signed `.app`.
- **`--snapshot=<variant>`** renders any canonical state to a PNG headlessly
  (`default` / `inspecting` / `mid-switch` / `daemon-dead` / `config` /
  `remove-confirm` / `spent` / `reauth` / `no-5h` / `no-5h-config` / `no-5h-overview` /
  `tab-gemini` / `gemini-default`;
  a design-review aid, not part of the normal run).

Deferred:

- **Packaging (partial)** — `.app` bundling done (`Scripts/package_app.sh`, ad-hoc
  signed). Still deferred: Sparkle auto-update, Developer-ID signing + notarization,
  Homebrew cask.
- Chip-click-to-inspect on the chain rail.

## Architecture

| File | Role |
|---|---|
| `DaemonStatus.swift` | `Codable` mirror of `status.json` (schema 1) + window/auth accessors |
| `Exhaustion.swift` | pure `ProfileStatus.spentTag` — the one definition of "a window is at its cap" |
| `DaemonClient.swift` | read `status.json`; switch/refresh/config over the socket (shell fallback); `reauth` spawns `clauth login <name>` |
| `Theme.swift` | color roles (one meaning per hue) + `UsageBar` (threshold tick) + `usageColor`/`resetHint` |
| `ForecastEngine.swift` | pure `fallback.rs::next_target` mirror — FALLBACK "would switch to X" prediction for daemons too old to publish `status.json.forecast` |
| `LivenessLadder.swift` | graded freshness (live / syncing / dead) on the 1s write cadence |
| `SwitchMachine.swift` | pure switch-lifecycle reducer (arm / pending / confirmed / failed) |
| `MenuBarLabelLadder.swift` | pure menu-bar label spec — all state in SF Symbol shape |
| `FleetUsage.swift` | pure cross-harness pool figures, the used/remaining axis, and `FleetLabelImage` — the whole menu-bar label drawn as one template NSImage |
| `ChainEdit.swift` | shared config vocabulary (presets, legends, removal gate) — one source of truth |
| `StatusModel.swift` | `@MainActor ObservableObject` — polls `status.json`, drives switch/config effects + inspection |
| `PanelView.swift` | panel orchestration: status strip → account list → detail card → chain rail → actions |
| `StatusStrip.swift` | the single exception surface (dead banner / switch lifecycle / wrap-off / zero-armed / forecast) |
| `AccountRow.swift` | one file-order account row + its right-click context menu |
| `AccountContextMenu.swift` | the row context menu (fast-path chain edits) |
| `DetailCard.swift` | the inspected account's windows, chain line, and the one switch surface (or the `auth_broken` reauth surface) |
| `ConfigView.swift` | inline `Configure` disclosure (threshold / last-resort flag / reorder / add-remove / wrap-off radio) |
| `AppMain.swift` | `@main` — `MenuBarExtra(.window)` app + `--snapshot` render mode |
| `Snapshot.swift` | headless `ImageRenderer` panel→PNG harness (design-review aid) |

The visual spec is **`docs/ccsbar/CBAR-4-DESIGN.md`** in the clauth repo (the
binding "Preflight" design); `docs/ccsbar/DESIGN.md` there covers the original
`MenuBarExtra(.window)` decision and the daemon IPC contract.
