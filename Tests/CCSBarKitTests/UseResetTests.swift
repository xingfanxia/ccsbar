import XCTest

@testable import CCSBarKit

/// The codex use-a-reset flow: argv shapes, the listing's table parser, the
/// menu's visibility rule, chooser + confirm copy, stdout/stderr → message
/// extraction, list → choose → confirm → spend routing, and the shared
/// captured-spawn helper — injected runners and fixture text throughout, no
/// daemon and never a clauth spawn (the helper test drives `/bin/sh`).
final class UseResetTests: XCTestCase {
    /// A status snapshot with one codex profile (`credits` banked, nil = key
    /// absent) and one claude profile.
    private func status(codex name: String = "cx", credits: Int?) throws -> DaemonStatus {
        let banked = credits.map { "\"codex_reset_credits\":\($0)," } ?? ""
        return try JSONDecoder().decode(DaemonStatus.self, from: Data("""
        {"schema":1,"generated_at":"2099-01-01T00:00:00+00:00","active_profile":"cl",
         "wrap_off":false,"refresh_interval_ms":90000,"fallback_chain":[],
         "profiles":[
          {"name":"cl","active":true,"windows":[]},
          {"name":"\(name)","active":false,"provider":"openai","harness":"codex",\(banked)
           "windows":[{"label":"5h","utilization_pct":12.4},{"label":"7d","utilization_pct":88.6}]}
         ]}
        """.utf8))
    }

    private func profile(_ s: DaemonStatus, _ name: String) throws -> ProfileStatus {
        try XCTUnwrap(s.profiles.first { $0.name == name })
    }

    @MainActor
    private func model(credits: Int? = 2) throws -> StatusModel {
        // .down liveness: the success path then skips the socket refresh, so
        // the routing tests exercise pure state with zero IO.
        StatusModel(preview: try status(credits: credits), liveness: .down)
    }

    // MARK: - argv (the contract with `clauth limit-reset`)

    func testListArgsSpendNothing() {
        XCTAssertEqual(DaemonClient.listResetsArgs("cx"), ["limit-reset", "cx", "--list"])
    }

    func testSpendArgsNameTheOneResetAndPassYes() {
        XCTAssertEqual(DaemonClient.useResetArgs("cx", id: Self.idA), ["limit-reset", "cx", Self.idA, "--yes"],
                       "clauth no longer picks a reset; a non-TTY spawn without --yes is refused")
    }

    // MARK: - The listing's table (fixture text — never a clauth spawn)

    static let idA = "RateLimitResetCredit_0123456789abcdef0123456789abcdef"
    static let idB = "RateLimitResetCredit_fedcba9876543210fedcba9876543210"

    /// The new binary's codex listing, byte for byte the shape `reset_table` prints.
    static let codexListing = """
    clauth: 'ax-codex-xfx' has 3 usage-limit resets available.

      ID                                                     LEFT  STATE  RESETS         EXPIRES           LABEL
      RateLimitResetCredit_0123456789abcdef0123456789abcdef  1/1   ready  usage windows  2026-12-01 04:25  Full reset
      RateLimitResetCredit_fedcba9876543210fedcba9876543210  1/1   ready  usage windows  2026-12-02 06:54  Full reset

    """

    func testCodexTableParsesByHeaderOffsets() throws {
        let rows = try XCTUnwrap(DaemonClient.parseResetTable(Self.codexListing))
        XCTAssertEqual(rows, [
            .init(id: Self.idA, left: "1/1", state: "ready", resets: "usage windows",
                  expires: "2026-12-01 04:25", label: "Full reset"),
            .init(id: Self.idB, left: "1/1", state: "ready", resets: "usage windows",
                  expires: "2026-12-02 06:54", label: "Full reset"),
        ])
        XCTAssertTrue(rows.allSatisfy(\.spendable))
    }

    func testClaudeTableKeepsSpacesInsideCellsAndReadsTheDashPlaceholder() throws {
        // A Claude account: RESETS names the window, LABEL carries spaces and
        // a `...` cut, STATE words with spaces, and an empty RESETS as `-`.
        let stdout = """
        clauth: 'ax-main' has 1/3 limit resets available.

          ID                    LEFT  STATE          RESETS                      EXPIRES           LABEL
          grant_01HZX4Q9        1/1   ready          seven_day_overage_included  2026-12-05 00:00  New model launch: one Fable reset for...
          grant_01HZX4QA        0/1   used           five_hour, seven_day        -                 limit reset
          grant_01HZX4QB        1/1   cooldown 2h    -                           2026-12-09 12:30  Weekly bonus
        """
        let rows = try XCTUnwrap(DaemonClient.parseResetTable(stdout))
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0], .init(id: "grant_01HZX4Q9", left: "1/1", state: "ready",
                                      resets: "seven_day_overage_included", expires: "2026-12-05 00:00",
                                      label: "New model launch: one Fable reset for..."))
        XCTAssertEqual(rows[1].resets, "five_hour, seven_day")
        XCTAssertEqual(rows[1].expires, "-")
        XCTAssertEqual(rows[2].state, "cooldown 2h", "a STATE with a space stays one cell")
        XCTAssertEqual(rows[2].resets, "-")
        XCTAssertEqual(rows.map(\.spendable), [true, false, false], "only `ready` is offered")
    }

    /// clauth's own pinned output (tests/inline/claude_reset.rs THREE_GRANTS_TABLE
    /// and tests/inline/codex_reset.rs's redeemed listing), copied verbatim.
    func testClauthsOwnPinnedTablesParse() throws {
        let claude = try XCTUnwrap(DaemonClient.parseResetTable("""
        clauth: 'cl1' has 3 limit resets available.

          ID      LEFT  STATE     RESETS              EXPIRES  LABEL
          g-old   1/1   ready     5h                  -        Old reset
          g-week  1/2   ready     5h, 7d              -        Weekly reset
          g-cool  1/1   cooldown  5h, seven_day_blue  -        limit reset
        """))
        XCTAssertEqual(claude.map(\.id), ["g-old", "g-week", "g-cool"])
        XCTAssertEqual(claude.map(\.resets), ["5h", "5h, 7d", "5h, seven_day_blue"])
        XCTAssertEqual(claude.map(\.label), ["Old reset", "Weekly reset", "limit reset"])
        XCTAssertEqual(claude.map(\.spendable), [true, true, false])

        let codex = try XCTUnwrap(DaemonClient.parseResetTable("""
        clauth: 'work' has 0 usage-limit resets available.

          ID  LEFT  STATE     RESETS         EXPIRES    LABEL
          r   0/1   redeemed  usage windows  no expiry  usage-limit reset
        """))
        XCTAssertEqual(codex, [.init(id: "r", left: "0/1", state: "redeemed", resets: "usage windows",
                                     expires: "no expiry", label: "usage-limit reset")])
        XCTAssertFalse(codex[0].spendable)
    }

    func testEveryNonReadyStateIsNotSpendable() {
        for state in ["used", "unavailable", "cooldown 3h 10m", "paused", "at limit only",
                      "redeemed", "expired", "-"] {
            let row = DaemonClient.LimitResetRow(id: "x", left: "1/1", state: state,
                                                 resets: "-", expires: "-", label: "l")
            XCTAssertFalse(row.spendable, state)
        }
    }

    func testACutIdIsNeverSpendable() throws {
        let stdout = """
          ID                                           LEFT  STATE  RESETS         EXPIRES    LABEL
          RateLimitResetCredit_0123456789abcdef012...  1/1   ready  usage windows  no expiry  Full reset
        """
        let rows = try XCTUnwrap(DaemonClient.parseResetTable(stdout))
        XCTAssertEqual(rows[0].expires, "no expiry")
        XCTAssertTrue(rows[0].idIsCut)
        XCTAssertFalse(rows[0].spendable, "a cut id names no reset — it must never be sent")
    }

    func testNoTableMeansNoList() {
        XCTAssertNil(DaemonClient.parseResetTable("clauth: no usage-limit resets available on 'cx'.\n"),
                     "headline-only output is not a table")
        XCTAssertNil(DaemonClient.parseResetTable(
            "Error: Anthropic answered the reset list for 'ax-main' with HTTP 429; no reset was used\n"))
        XCTAssertNil(DaemonClient.parseResetTable(""))
        // Offsets that don't line up (a shifted row) reject the table, never guess an id.
        XCTAssertNil(DaemonClient.parseResetTable("""
          ID     LEFT  STATE  RESETS  EXPIRES  LABEL
          ab cd  1/1   ready  -       -        x
        """))
    }

    func testTheTableEndsAtATrailingNote() throws {
        let stdout = Self.codexListing.trimmingCharacters(in: .newlines)
            + "\nclauth: a usage-limit reset sent at 10:00 got no answer; run `clauth limit-reset cx X` to re-send it.\n"
        XCTAssertEqual(try XCTUnwrap(DaemonClient.parseResetTable(stdout)).count, 2)
    }

    func testListOutcomeClassification() throws {
        XCTAssertEqual(
            DaemonClient.resetListOutcome(name: "ax-codex-xfx", status: 0, signaled: false,
                                          stdout: Self.codexListing, stderr: ""),
            .listed(try XCTUnwrap(DaemonClient.parseResetTable(Self.codexListing))))
        // `Error:` at exit 0 (seen through a pipe on a 429): no list.
        XCTAssertEqual(
            DaemonClient.resetListOutcome(
                name: "ax-main", status: 0, signaled: false, stdout: "",
                stderr: "Error: Anthropic answered the reset list for 'ax-main' with HTTP 429; no reset was used\n"),
            .failed("Anthropic answered the reset list for 'ax-main' with HTTP 429; no reset was used"))
        XCTAssertEqual(
            DaemonClient.resetListOutcome(name: "cx", status: 1, signaled: false, stdout: "",
                                          stderr: "Error: codex rejected the stored access token\n"),
            .failed("Codex rejected the stored access token"))
        XCTAssertEqual(
            DaemonClient.resetListOutcome(name: "cx", status: 0, signaled: false,
                                          stdout: "clauth: no usage-limit resets available on 'cx'.\n", stderr: ""),
            .failed("No usage-limit resets available on 'cx'."),
            "headline only: clauth's own sentence")
        guard case .failed(let killed) = DaemonClient.resetListOutcome(
            name: "cx", status: 15, signaled: true, stdout: "", stderr: "")
        else { return XCTFail("a killed listing is a failure") }
        XCTAssertTrue(killed.contains("no reset was used"), "a listing never spends")
    }

    // MARK: - Visibility rule (the menu item)

    @MainActor
    func testMenuOffersAResetOnlyOnACodexRowWithOneBanked() throws {
        XCTAssertTrue(StatusModel.offersUseReset(try profile(try status(credits: 2), "cx")))
        XCTAssertTrue(StatusModel.offersUseReset(try profile(try status(credits: 1), "cx")))
        XCTAssertFalse(StatusModel.offersUseReset(try profile(try status(credits: 0), "cx")),
                       "zero banked: nothing to spend")
        XCTAssertFalse(StatusModel.offersUseReset(try profile(try status(credits: nil), "cx")),
                       "an absent count (older daemon, no poll yet) is not a count")
        XCTAssertFalse(StatusModel.offersUseReset(try profile(try status(credits: 2), "cl")),
                       "a claude row never offers it")
    }

    func testMenuTitleCarriesTheCount() {
        XCTAssertEqual(StatusModel.useResetMenuTitle(2), "Use a usage-limit reset… (2 left)")
    }

    // MARK: - Chooser + confirm copy (pure)

    private static func row(id: String = idA, state: String = "ready", resets: String = "usage windows",
                            expires: String = "2026-12-01 04:25", label: String = "Full reset")
        -> DaemonClient.LimitResetRow
    {
        .init(id: id, left: "1/1", state: state, resets: resets, expires: expires, label: label)
    }

    func testPromptNamesTheResetWhatItResetsItsExpiryTheUsageAndFinality() {
        XCTAssertEqual(
            StatusModel.useResetPrompt("cx", reset: Self.row(), fiveHourPct: 12.4, weeklyPct: 88.6),
            "Use “Full reset” on 'cx'? It resets usage windows and expires 2026-12-01 04:25."
                + " Now: 5h 12% · weekly 89% used. A used reset can't be returned.")
        let untitled = StatusModel.useResetPrompt(
            "cx", reset: Self.row(expires: "no expiry", label: "usage-limit reset"),
            fiveHourPct: nil, weeklyPct: 40)
        XCTAssertEqual(untitled,
                       "Use a usage-limit reset on 'cx'? It resets usage windows and has no expiry."
                           + " Now: weekly 40% used. A used reset can't be returned.",
                       "clauth's generic label isn't quoted as a title")
        let bare = StatusModel.useResetPrompt(
            "cl", reset: Self.row(resets: "-", expires: "-", label: "limit reset"), fiveHourPct: nil, weeklyPct: nil)
        XCTAssertEqual(bare, "Use a usage-limit reset on 'cl'? A used reset can't be returned.",
                       "no cells, no figures → no empty clauses")
    }

    func testOfferLineReadsLabelResetsExpiry() {
        XCTAssertEqual(StatusModel.resetOfferLine(Self.row()), "Full reset · usage windows · expires 2026-12-01 04:25")
        XCTAssertEqual(StatusModel.resetOfferLine(Self.row(resets: "-", expires: "-", label: "limit reset")), "",
                       "nothing but placeholders")
    }

    func testChooserSaysWhatTheListingHeldButDoesNotOffer() {
        XCTAssertEqual(StatusModel.chooseResetPrompt("cx", listing: [Self.row(), Self.row(id: Self.idB)]),
                       "Which usage-limit reset should 'cx' use? A used reset can't be returned.")
        XCTAssertEqual(
            StatusModel.chooseResetPrompt("cx", listing: [
                Self.row(), Self.row(id: Self.idB), Self.row(id: "u1", state: "used"),
                Self.row(id: "u2", state: "used"), Self.row(id: "abc...")]),
            "Which usage-limit reset should 'cx' use? A used reset can't be returned."
                + " Not offered: 2 used · id cut short.")
    }

    func testNothingSpendableNamesClauthsStatesAndACutId() {
        XCTAssertEqual(StatusModel.noSpendableReset("cx", []), "No usage-limit resets available on 'cx'.")
        XCTAssertEqual(StatusModel.noSpendableReset("cx", [Self.row(state: "cooldown 2h")]),
                       "No usage-limit reset on 'cx' can be used now (cooldown 2h).")
        let cut = StatusModel.noSpendableReset("cx", [Self.row(id: "RateLimitResetCredit_0123...")])
        XCTAssertTrue(cut.contains("id cut short"))
        XCTAssertTrue(cut.contains("was not sent"))
        XCTAssertTrue(cut.contains("`clauth limit-reset cx`"))
    }

    @MainActor
    func testPendingQuestionSelfHealsWhenTheTargetOrItsCountIsGone() throws {
        let armed = try model(credits: 2)
        armed.armReset("cx", listing: [Self.row()])
        XCTAssertEqual(armed.pendingResetPrompt,
                       StatusModel.useResetPrompt("cx", reset: Self.row(), fiveHourPct: 12.4, weeklyPct: 88.6),
                       "the row's 5h and 7d figures land in their own slots")

        let spent = try model(credits: 0)
        spent.armReset("cx", listing: [Self.row(), Self.row(id: Self.idB)])
        XCTAssertNil(spent.pendingResetPrompt, "count dropped to 0 while the question sat open")
        XCTAssertNil(spent.pendingResetChoices)

        let gone = try model(credits: 2)
        gone.armReset("renamed-away", listing: [Self.row()])
        XCTAssertNil(gone.pendingResetPrompt, "a confirm must never outlive its target")
    }

    @MainActor
    func testAStaleArmIsDroppedNotJustHiddenSoItNeverReturnsUnprompted() throws {
        // Armed with 1 banked, then spent elsewhere (count 0): the arm must be
        // CLEARED, or a reset granted days later revives the question by itself.
        let m = try model(credits: 1)
        m.armReset("cx", listing: [Self.row()])
        m.dropStaleResetArm(against: try status(credits: 0))
        XCTAssertNil(m.pendingReset, "a spent target drops the arm")
        XCTAssertTrue(m.resetListing.isEmpty, "and its listing with it")
        XCTAssertNil(m.chosenResetID)
        m.dropStaleResetArm(against: try status(credits: 1))
        XCTAssertNil(m.pendingResetPrompt, "a new grant must not re-show a confirm nobody re-armed")

        // Target gone, or no status at all (daemon down): same.
        let renamed = try model(credits: 2)
        renamed.armReset("cx", listing: [Self.row()])
        renamed.dropStaleResetArm(against: try status(codex: "other", credits: 2))
        XCTAssertNil(renamed.pendingReset)
        let blind = try model(credits: 2)
        blind.armReset("cx", listing: [Self.row()])
        blind.dropStaleResetArm(against: nil)
        XCTAssertNil(blind.pendingReset)

        // A still-valid target keeps its arm.
        let live = try model(credits: 2)
        live.armReset("cx", listing: [Self.row()])
        live.dropStaleResetArm(against: try status(credits: 1))
        XCTAssertEqual(live.pendingReset, "cx")
    }

    // MARK: - stdout / stderr → message (pure)

    func testSummaryIsTheFirstStdoutLineWithoutThePrefix() {
        let stdout = """

        clauth: used a usage-limit reset on 'cx': 2 window(s) reopened, 0 left.
        the daemon shows the new usage at its next poll.

        """
        XCTAssertEqual(DaemonClient.useResetSummary(stdout: stdout),
                       "Used a usage-limit reset on 'cx': 2 window(s) reopened, 0 left.")
        XCTAssertEqual(DaemonClient.useResetSummary(stdout: "reset done\n"), "Reset done",
                       "an unprefixed line passes through")
        XCTAssertNil(DaemonClient.useResetSummary(stdout: " \n\n"))
    }

    func testFailureReasonDropsRustsErrorPrefixAndKeepsTheWholeRefusal() {
        XCTAssertEqual(
            DaemonClient.useResetFailureReason(
                stderr: "Error: nothing to reset on 'cx' right now; no reset was used\n", exitStatus: 1),
            "Nothing to reset on 'cx' right now; no reset was used")
        XCTAssertEqual(
            DaemonClient.useResetFailureReason(
                stderr: "Error: that reset is no longer available\nsee: clauth limit-reset cx --list\n",
                exitStatus: 1),
            "That reset is no longer available — see: clauth limit-reset cx --list")
        XCTAssertEqual(DaemonClient.useResetFailureReason(stderr: "\n", exitStatus: 2),
                       "clauth limit-reset exited 2")
    }

    func testOutcomeClassification() {
        XCTAssertEqual(
            DaemonClient.useResetOutcome(
                name: "cx", status: 0, signaled: false,
                stdout: "clauth: used a usage-limit reset on 'cx'\n", stderr: ""),
            .used(summary: "Used a usage-limit reset on 'cx'"))
        XCTAssertEqual(
            DaemonClient.useResetOutcome(name: "cx", status: 1, signaled: false,
                                         stdout: "", stderr: "Error: no usage-limit resets available on 'cx'\n"),
            .failed("No usage-limit resets available on 'cx'"))
        // A signal death is the one outcome clauth never reported: it must not
        // read as "nothing happened", or a retry could spend a second reset.
        guard case .failed(let killed) = DaemonClient.useResetOutcome(
            name: "cx", status: 15, signaled: true, stdout: "", stderr: "")
        else { return XCTFail("a killed spawn is a failure") }
        XCTAssertTrue(killed.contains("may or may not"))
        XCTAssertTrue(killed.contains("clauth limit-reset cx --list"))
    }

    // MARK: - List → choose → confirm → spend (injected runners — no spawn)

    @MainActor
    func testAFailedListingShowsClauthsWordsAndArmsNothing() async throws {
        let model = try model()
        model.requestReset("cx", runList: { _ in
            .failed("Anthropic answered the reset list for 'cx' with HTTP 429; no reset was used")
        })
        XCTAssertEqual(model.resetListInFlight, "cx", "the row shows the listing as busy")
        XCTAssertTrue(model.useResetBlocked, "no second listing or spend while one runs")
        await settleList(model)
        XCTAssertEqual(model.lastCommandError,
                       "Anthropic answered the reset list for 'cx' with HTTP 429; no reset was used")
        XCTAssertNil(model.pendingReset)
        XCTAssertNil(RowConfirm.armed(for: "cx", in: model))
    }

    @MainActor
    func testAListingWithNothingReadyIsAnErrorNotAQuestion() async throws {
        let model = try model()
        model.requestReset("cx", runList: { _ in
            .listed([Self.row(state: "used"), Self.row(id: "RateLimitResetCredit_0123...")])
        })
        await settleList(model)
        XCTAssertEqual(model.lastCommandError?.hasPrefix("No usage-limit reset on 'cx' can be used now (used · id cut short)."),
                       true)
        XCTAssertNil(model.pendingReset)
    }

    @MainActor
    func testOneSpendableResetGoesStraightToTheConfirmAndSpendsThatId() async throws {
        let model = try model()
        model.requestReset("cx", runList: { _ in .listed([Self.row(state: "used", label: "Old"), Self.row(id: Self.idB)]) })
        await settleList(model)
        guard case .reset(let prompt)? = RowConfirm.armed(for: "cx", in: model) else {
            return XCTFail("one ready reset → the confirm naming it, no chooser")
        }
        XCTAssertTrue(prompt.hasPrefix("Use “Full reset” on 'cx'?"))
        let spent = IDs()
        var repolls: [String] = []
        model.confirmReset(
            runReset: { name, id in
                spent.add("\(name) \(id)")
                return .used(summary: "Used a usage-limit reset on 'cx': 2 window(s) reopened, 1 left.")
            },
            repoll: { name, quiet in repolls.append("\(name):\(quiet ? "quiet" : "loud")") })
        XCTAssertNil(model.pendingReset, "confirm consumes the armed state")
        XCTAssertEqual(model.resetInFlight, "cx", "in-flight marks synchronously")
        XCTAssertTrue(model.useResetBlocked, "the menu item disables while the spawn runs")
        await settle(model)
        XCTAssertEqual(spent.all, ["cx \(Self.idB)"], "the spend carries the confirmed id, once")
        XCTAssertNil(model.resetInFlight)
        XCTAssertEqual(model.lastCommandNotice, "Used a usage-limit reset on 'cx': 2 window(s) reopened, 1 left.")
        XCTAssertNil(model.lastCommandError)
        XCTAssertEqual(repolls, ["cx:loud"], "success forces a re-poll so the bars and count update now")
    }

    @MainActor
    func testSeveralAskWhichThenConfirmTheChosenOneThenSpendIt() async throws {
        let model = try model()
        model.requestReset("cx", runList: { _ in .listed([Self.row(), Self.row(id: Self.idB, expires: "2026-12-02 06:54")]) })
        await settleList(model)
        guard case .chooseReset(let choices)? = RowConfirm.armed(for: "cx", in: model) else {
            return XCTFail("several → the row asks which")
        }
        XCTAssertEqual(choices.offers.map(\.id), [Self.idA, Self.idB], "the listing's order")
        XCTAssertNil(model.pendingResetPrompt, "no confirm before a choice")
        model.confirmReset(runReset: { _, _ in
            XCTFail("nothing chosen, nothing confirmed — nothing spent")
            return .unreachable
        })
        XCTAssertNil(model.resetInFlight)
        XCTAssertNotNil(model.pendingResetChoices, "the row keeps asking")

        model.chooseReset("not-on-offer")
        XCTAssertNil(model.chosenResetID, "only an offered id can be chosen")
        model.chooseReset(Self.idB)
        guard case .reset(let prompt)? = RowConfirm.armed(for: "cx", in: model) else {
            return XCTFail("a choice leads to the confirm naming it")
        }
        XCTAssertTrue(prompt.contains("expires 2026-12-02 06:54"), "the confirm names the chosen reset")
        let spent = IDs()
        model.confirmReset(runReset: { _, id in spent.add(id); return .used(summary: nil) }, repoll: { _, _ in })
        await settle(model)
        XCTAssertEqual(spent.all, [Self.idB])
        XCTAssertEqual(model.lastCommandNotice, "Used a usage-limit reset on 'cx'.",
                       "success without a summary still says what happened")
    }

    @MainActor
    func testCancelAtEitherStepSpendsNothing() async throws {
        let model = try model()
        model.armReset("cx", listing: [Self.row(), Self.row(id: Self.idB)])
        model.cancelReset()
        XCTAssertNil(model.pendingReset)
        XCTAssertTrue(model.resetListing.isEmpty)
        model.armReset("cx", listing: [Self.row()])
        model.cancelReset()
        XCTAssertNil(model.chosenResetID)
        model.confirmReset(runReset: { _, _ in
            XCTFail("a cancelled confirm spends nothing")
            return .unreachable
        })
        XCTAssertNil(model.resetInFlight, "cancel never spawns anything")
    }

    @MainActor
    func testFailureSurfacesClauthsWordsAndNoNotice() async throws {
        let model = try model()
        let calls = Calls()
        var repolls: [String] = []
        model.armReset("cx", listing: [Self.row()])
        model.confirmReset(
            runReset: { _, _ in
                calls.hit()
                return .failed("That reset is no longer available")
            },
            repoll: { name, quiet in repolls.append("\(name):\(quiet ? "quiet" : "loud")") })
        await settle(model)
        XCTAssertEqual(model.lastCommandError, "That reset is no longer available")
        XCTAssertNil(model.lastCommandNotice)
        XCTAssertEqual(calls.count, 1, "a failure — possibly unconfirmed — is never retried")
        XCTAssertEqual(repolls, ["cx:quiet"],
                       "an unconfirmed outcome still re-polls the count, quietly so the error stays up")
    }

    @MainActor
    func testQuietRefreshNeverTouchesTheErrorBanner() async throws {
        let model = try model()
        model.showError("The reset may or may not have gone through.")
        for outcome in [CommandOutcome.unreachable, .daemonError(code: "x", message: "boom")] {
            let done = expectation(description: "refresh work ran")
            model.refreshQuietly("cx", work: { done.fulfill(); return outcome })
            await fulfillment(of: [done], timeout: 5)
            for _ in 0..<5 { await Task.yield() }
            XCTAssertEqual(model.lastCommandError, "The reset may or may not have gone through.")
        }
    }

    @MainActor
    func testMissingBinaryPointsAtTheTerminalCommand() async throws {
        let model = try model()
        model.armReset("cx", listing: [Self.row()])
        var repolls = 0
        model.confirmReset(runReset: { _, _ in .unreachable }, repoll: { _, _ in repolls += 1 })
        await settle(model)
        XCTAssertEqual(repolls, 0, "nothing ran, so there is nothing to re-poll")
        XCTAssertEqual(model.lastCommandError,
                       "Couldn't find the clauth binary. Run `clauth limit-reset cx` in a terminal.")

        let listing = try self.model()
        listing.requestReset("cx", runList: { _ in .unreachable })
        await settleList(listing)
        XCTAssertEqual(listing.lastCommandError,
                       "Couldn't find the clauth binary. Run `clauth limit-reset cx` in a terminal.")
    }

    @MainActor
    func testConfirmWaitsWhileALoginIsInFlight() throws {
        // A login rewrites the very profile limit-reset reads. The armed state
        // stays armed so the user can confirm once the login settles.
        let model = try model()
        model.armReset("cx", listing: [Self.row()])
        model.reauth("cx", codex: true, mode: .capture, run: { _ in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return .ok
        })
        XCTAssertTrue(model.useResetBlocked)
        model.confirmReset(runReset: { _, _ in
            XCTFail("a reset must never spawn while a login is in flight")
            return .unreachable
        })
        XCTAssertNil(model.resetInFlight)
        XCTAssertEqual(model.pendingReset, "cx")
        model.requestReset("cx", runList: { _ in
            XCTFail("nor a listing")
            return .unreachable
        })
        XCTAssertNil(model.resetListInFlight)
    }

    @MainActor
    func testConfirmWaitsWhileADeleteIsInFlight() throws {
        let model = try model()
        model.deleteInFlight = "cx"
        XCTAssertTrue(model.useResetBlocked)
        model.armReset("cx", listing: [Self.row()])
        model.confirmReset(runReset: { _, _ in
            XCTFail("a reset must never spawn while a delete is in flight")
            return .unreachable
        })
        XCTAssertNil(model.resetInFlight)
        XCTAssertEqual(model.pendingReset, "cx")
    }

    @MainActor
    func testStaleOrSpentTargetDropsTheArmWithoutSpawning() throws {
        for (m, target) in [(try model(credits: 0), "cx"), (try model(credits: 2), "gone")] {
            m.armReset(target, listing: [Self.row()])
            m.confirmReset(runReset: { _, _ in
                XCTFail("nothing to spend — the spawn must not fire")
                return .unreachable
            })
            XCTAssertNil(m.pendingReset, "the armed state drops with its target")
            XCTAssertNil(m.resetInFlight)
        }
    }

    // MARK: - Captured spawn (shared by delete and limit-reset) — `/bin/sh`, never clauth

    func testCaptureReadsBothStreamsAndTheExitStatus() async {
        let result = await DaemonClient.runCapturing(
            "/bin/sh", ["-c", "printf 'out-line\\n'; printf 'err-line\\n' >&2; exit 3"],
            timeout: .seconds(10))
        XCTAssertEqual(result, .exited(status: 3, signaled: false,
                                       stdout: Data("out-line\n".utf8), stderr: Data("err-line\n".utf8)))
    }

    func testCaptureDoesNotDeadlockOnOutputPastThePipeBuffer() async {
        // 256 KiB on EACH stream — far past the 64 KiB pipe buffer. A drain that
        // waited for exit would park the child in write() until the watchdog.
        let result = await DaemonClient.runCapturing(
            "/bin/sh", ["-c", "head -c 262144 /dev/zero; head -c 262144 /dev/zero >&2"],
            timeout: .seconds(10))
        guard case .exited(let status, let signaled, let out, let err) = result else {
            return XCTFail("the spawn must run")
        }
        XCTAssertEqual(status, 0)
        XCTAssertFalse(signaled, "finished on its own, not by the watchdog")
        XCTAssertEqual(out.count, 262_144)
        XCTAssertEqual(err.count, 262_144)
    }

    func testCaptureWatchdogKillsAWedgedChildAndSaysSo() async {
        let result = await DaemonClient.runCapturing(
            "/bin/sh", ["-c", "exec sleep 30"], timeout: .milliseconds(200))
        guard case .exited(_, let signaled, _, _) = result else {
            return XCTFail("the spawn must run")
        }
        XCTAssertTrue(signaled, "a watchdog kill must be distinguishable from a clean exit")
    }

    /// A thread-safe call counter for the `@Sendable` injected runner.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func hit() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    /// The ids an injected spend runner was handed, thread-safe.
    private final class IDs: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []
        func add(_ id: String) { lock.lock(); ids.append(id); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return ids }
    }

    /// Yield the main actor until the listing Task has completed, or a cap elapses.
    @MainActor
    private func settleList(_ model: StatusModel) async {
        for _ in 0..<200 where model.resetListInFlight != nil {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// Yield the main actor until the reset Task has completed, or a cap elapses.
    @MainActor
    private func settle(_ model: StatusModel) async {
        for _ in 0..<200 where model.resetInFlight != nil {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}
