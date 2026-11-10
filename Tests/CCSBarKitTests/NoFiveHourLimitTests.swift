import Foundation
import XCTest

@testable import CCSBarKit

/// Claude's top plan lost its 5h window in 2026-11: its reads carry only `7d` and
/// the per-model `7d fable`, and auto-switch judges it on the weekly lines. These
/// pin the model decisions every surface reads — the weekly hero (flag OR the
/// window shape), the member's weekly line, the inert 5h control (flag ONLY), the
/// menu-bar figure, and the sentences — plus that a plan WITH a 5h window is
/// unchanged.
final class NoFiveHourLimitTests: XCTestCase {
    /// Resets a year out, so every window is live whatever the clock says.
    private let reset = "2099-01-01T00:00:00+00:00"

    private func windows(fiveH: Double?, sevenD: Double?, fable: Double? = nil) -> String {
        [
            fiveH.map { #"{"label":"5h","utilization_pct":\#($0),"resets_at":"\#(reset)"}"# },
            sevenD.map { #"{"label":"7d","utilization_pct":\#($0),"resets_at":"\#(reset)"}"# },
            fable.map { #"{"label":"7d fable","utilization_pct":\#($0),"resets_at":"\#(reset)"}"# },
        ].compactMap { $0 }.joined(separator: ",")
    }

    private func profile(
        _ name: String, active: Bool = false, position: Int? = 1,
        fiveH: Double? = nil, sevenD: Double? = nil, fable: Double? = nil,
        flag: Bool? = nil, harness: String? = nil, provider: String = "anthropic",
        armed: Bool = true, checkWeekly: Bool = true, weeklyOverride: Double? = nil
    ) -> String {
        let fallback = position.map {
            let wt = weeklyOverride.map { "\($0)" } ?? "null"
            return #""fallback":{"position":\#($0),"threshold":95,"armed":\#(armed),"check_weekly":\#(checkWeekly),"weekly_threshold":\#(wt)},"#
        } ?? ""
        let flagJSON = flag.map { #""no_five_hour_limit":\#($0),"# } ?? ""
        let harnessJSON = harness.map { #""harness":"\#($0)","# } ?? ""
        return #"""
        {"name":"\#(name)","active":\#(active),"provider":"\#(provider)",\#(fallback)\#(flagJSON)\#(harnessJSON)"windows":[\#(windows(fiveH: fiveH, sevenD: sevenD, fable: fable))]}
        """#
    }

    private func status(
        active: String? = "ultra", chain: [String] = ["ultra", "max"],
        weeklyLine: Double = 98, forecastTo: String = "max", profiles: [String]
    ) throws -> DaemonStatus {
        let activeJSON = active.map { "\"\($0)\"" } ?? "null"
        let chainJSON = chain.map { "\"\($0)\"" }.joined(separator: ",")
        let json = #"""
        {"schema":2,"generated_at":"2099-01-01T00:00:00+00:00","active_profile":\#(activeJSON),
         "wrap_off":false,"refresh_interval_ms":90000,"weekly_switch_threshold":\#(weeklyLine),
         "fallback_chain":[\#(chainJSON)],"forecast":{"action":"switch","to":"\#(forecastTo)"},
         "profiles":[\#(profiles.joined(separator: ","))]}
        """#
        return try JSONDecoder().decode(DaemonStatus.self, from: Data(json.utf8))
    }

    private func one(_ json: String) throws -> ProfileStatus {
        try JSONDecoder().decode(ProfileStatus.self, from: Data(json.utf8))
    }

    // MARK: - Decode + the weekly hero

    func testFlagDecodesAndDefaultsToFalse() throws {
        XCTAssertTrue(try one(profile("u", sevenD: 40, flag: true)).noFiveHourLimit)
        XCTAssertFalse(try one(profile("u", sevenD: 40, flag: false)).noFiveHourLimit)
        // Older daemons never send the key.
        XCTAssertFalse(try one(profile("u", fiveH: 10, sevenD: 40)).noFiveHourLimit)
    }

    func testWeeklyHeroFromTheFlagOrTheWindowShape() throws {
        // The daemon says so.
        XCTAssertTrue(try one(profile("u", sevenD: 40, fable: 5, flag: true)).weeklyHero)
        // No flag yet, but the read has a 7d and no 5h — the shape codex rows render.
        XCTAssertTrue(try one(profile("u", sevenD: 40, fable: 5)).weeklyHero)
        // A plan WITH a 5h window keeps the 5h hero.
        XCTAssertFalse(try one(profile("m", fiveH: 30, sevenD: 40, fable: 5)).weeklyHero)
        // Nothing read yet is not a weekly-hero inference.
        XCTAssertFalse(try one(profile("m")).weeklyHero)
        // Codex and third-party rows have their own paths.
        XCTAssertFalse(try one(profile("c", sevenD: 40, harness: "codex", provider: "openai")).weeklyHero)
        XCTAssertFalse(try one(profile("t", sevenD: 40, provider: "zai")).weeklyHero)
    }

    func testHeroWindowIsTheWeekWithoutA5hWindow() throws {
        let p = try one(profile("u", sevenD: 62, fable: 5, flag: true))
        XCTAssertEqual(p.heroWindow?.label, "7d")
        XCTAssertEqual(p.heroPct, 62)
    }

    // MARK: - Member weekly line (clauth member_weekly_line)

    func testMemberWeeklyLineMirrorsTheDaemon() throws {
        let s = try status(weeklyLine: 95, profiles: [
            profile("ultra", active: true, sevenD: 40, flag: true),
            profile("max", position: 2, fiveH: 1, sevenD: 1, weeklyOverride: 90),
            profile("off", position: 3, sevenD: 1, checkWeekly: false, weeklyOverride: 90),
            profile("solo", position: nil, sevenD: 1),
        ])
        XCTAssertEqual(s.memberWeeklyLine(s.profiles[0]), 95)  // chain line
        XCTAssertEqual(s.memberWeeklyLine(s.profiles[1]), 90)  // its override
        XCTAssertEqual(s.memberWeeklyLine(s.profiles[2]), 100) // gate off → hard cap
        XCTAssertEqual(s.memberWeeklyLine(s.profiles[3]), 95)  // non-member
    }

    // MARK: - The inert 5h control is keyed on the FLAG only

    func testFiveHourThresholdIsInertOnlyWhenTheDaemonSaysSo() throws {
        XCTAssertFalse(ChainEdit.offersFiveHourThreshold(try one(profile("u", sevenD: 40, flag: true))))
        // A 5h window missing for one tick on a plan that HAS the limit keeps its knob.
        XCTAssertTrue(ChainEdit.offersFiveHourThreshold(try one(profile("u", sevenD: 40))))
        XCTAssertTrue(ChainEdit.offersFiveHourThreshold(try one(profile("m", fiveH: 30, sevenD: 40))))
        // Codex already offers none.
        XCTAssertFalse(ChainEdit.offersFiveHourThreshold(
            try one(profile("c", sevenD: 40, harness: "codex", provider: "openai"))))
    }

    func testChipNamesTheWeeklyAxis() {
        XCTAssertEqual(ChainEdit.chipThresholdLabel(95, weeklyAxis: true, weeklyLine: 90), "7d@90")
        XCTAssertEqual(ChainEdit.chipThresholdLabel(95, weeklyAxis: false, weeklyLine: 90), "@95")
        XCTAssertEqual(ChainEdit.weeklyLineChipLabel(98), "7d @ 98%")
    }

    // MARK: - Menu-bar figure

    private func spec(_ s: DaemonStatus) -> MenuBarLabelLadder.Spec {
        MenuBarLabelLadder.spec(status: s, switchInFlight: false, rotationFlash: nil,
                                now: Date(timeIntervalSince1970: 4_070_908_800 - 1))
    }

    func testLabelReadsTheWeekAgainstTheMemberLine() throws {
        // 62% of the week, line 98 → a real figure, normal rung (not the bare name).
        let normal = spec(try status(profiles: [
            profile("ultra", active: true, sevenD: 62, fable: 90, flag: true),
            profile("max", position: 2, fiveH: 1, sevenD: 1),
        ]))
        XCTAssertEqual(normal.text, "ultra 62%")
        XCTAssertTrue(normal.showsFleetBars)
        XCTAssertFalse(normal.nearThresholdDot)

        // Past 0.8 × its own override (90 → 72): the near-threshold dot.
        let near = spec(try status(profiles: [
            profile("ultra", active: true, sevenD: 80, flag: true, weeklyOverride: 90),
            profile("max", position: 2, fiveH: 1, sevenD: 1),
        ]))
        XCTAssertTrue(near.nearThresholdDot)

        // At the weekly line: the high gauge. Inferred from the shape (no flag).
        let high = spec(try status(profiles: [
            profile("ultra", active: true, sevenD: 98.4),
            profile("max", position: 2, fiveH: 1, sevenD: 1),
        ]))
        XCTAssertEqual(high.symbol, "gauge.with.dots.needle.bottom.100percent")
        XCTAssertEqual(high.text, "ultra 98%")
    }

    func testLabelForA5hPlanIsUnchanged() throws {
        // 5h 84 ≥ 0.8 × 95, while the week (30) is far from its line: the 5h
        // figure and threshold still drive the rung.
        let out = spec(try status(active: "max", profiles: [
            profile("ultra", sevenD: 10, flag: true),
            profile("max", active: true, position: 2, fiveH: 84, sevenD: 30),
        ]))
        XCTAssertEqual(out.text, "max 84%")
        XCTAssertTrue(out.nearThresholdDot)
    }

    func testFleetPoolReadsTheWeekForBothShapes() throws {
        let s = try status(profiles: [
            profile("ultra", active: true, sevenD: 60, fable: 99, flag: true),
            profile("max", position: 2, fiveH: 90, sevenD: 20),
        ])
        // The per-model Fable week stays out; the mean is over the two weeks.
        XCTAssertEqual(FleetUsage.compute(s).claude, 40)
    }

    // MARK: - Sentences

    @MainActor
    func testSentencesQuoteTheWeeklyLineWithoutA5hLimit() throws {
        let s = try status(profiles: [
            profile("ultra", active: true, sevenD: 62, fable: 5, flag: true, weeklyOverride: 90),
            profile("max", position: 2, fiveH: 1, sevenD: 1),
        ])
        let model = StatusModel(preview: s)
        XCTAssertEqual(model.forecastSentence,
                       "Watching ultra — would switch to max at 90% of the weekly window")
        XCTAssertTrue(model.livenessStamp(remaining: false).hasPrefix("now 62% of the week · "))
        XCTAssertEqual(model.chainLine(for: s.profiles[0]),
                       "1st in chain · watched now — would rotate to max at 90% of the weekly window")
        // A 5h member in the same chain still speaks the 5h window.
        XCTAssertEqual(model.chainLine(for: s.profiles[1]),
                       "2nd in chain · leaves at 95% of the 5h window")
    }

    @MainActor
    func testSentencesForA5hPlanAreUnchanged() throws {
        let s = try status(active: "max", chain: ["max", "ultra"], forecastTo: "ultra", profiles: [
            profile("max", active: true, fiveH: 42, sevenD: 30),
            profile("ultra", position: 2, sevenD: 10, flag: true),
        ])
        let model = StatusModel(preview: s)
        XCTAssertEqual(model.forecastSentence, "Watching max — would switch to ultra at 95%")
        XCTAssertTrue(model.livenessStamp(remaining: false).hasPrefix("now 42% · "))
        XCTAssertEqual(model.chainLine(for: s.profiles[1]),
                       "2nd in chain · leaves at 98% of the weekly window")
    }
}
