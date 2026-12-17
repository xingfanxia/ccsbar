import XCTest
@testable import CCSBarKit

private actor MockAgy {
    var calls: [AgyCommand] = []
    var active = "default"
    var profiles = ["default", "work"]
    var fail = false

    func failCommands() { fail = true }

    func run(_ command: AgyCommand) -> Data? {
        calls.append(command)
        switch command {
        case .list:
            return try? JSONSerialization.data(withJSONObject: ["active": active, "profiles": profiles])
        case .usage:
            guard !fail else { return nil }
            return Data("""
            {"groups":[{"name":"Gemini Models","buckets":[
              {"window":"5h","remaining_fraction":0.8,"reset_time":"2026-12-17T21:41:57Z"},
              {"window":"weekly","remaining_fraction":1}]},
              {"name":"Claude and GPT Models","buckets":[{"window":"5h","remaining_fraction":0}]}]}
            """.utf8)
        case .select(let name):
            guard !fail else { return nil }
            active = name
        case .add(let name):
            guard !fail else { return nil }
            profiles.append(name)
        }
        return Data()
    }
}

@MainActor
final class AgyTests: XCTestCase {
    func testCLIArguments() {
        XCTAssertNil(ProviderTab.gemini.harness)
        XCTAssertEqual(AgyCommand.list.arguments, ["agy", "list", "--json"])
        XCTAssertEqual(AgyCommand.usage("work").arguments, ["agy", "usage", "work", "--json"])
        XCTAssertEqual(AgyCommand.select("work").arguments, ["agy", "switch", "work"])
        XCTAssertEqual(AgyCommand.add("work").arguments, ["login", "work", "--agy", "--new"])
    }

    func testInspectOnlyReadsAndSwitchUsesSeparateRosterEvenWithoutDaemon() async throws {
        let mock = MockAgy()
        let run: AgyRunner = { await mock.run($0) }
        let model = StatusModel(preview: nil, liveness: .down, tab: .gemini)
        model.readAgy(run: run)
        await model.agyRead?.value
        XCTAssertEqual(model.agy.inspected, "default")
        model.readAgy(inspect: "work", reload: false, run: run)
        await model.agyRead?.value
        XCTAssertEqual(model.agy.inspected, "work")
        XCTAssertEqual(model.agy.list?.active, "default")
        let groups = try XCTUnwrap(model.agy.usage?.groups)
        XCTAssertEqual(groups.map(\.name), ["Gemini Models", "Claude and GPT Models"])
        XCTAssertEqual(groups.flatMap(\.buckets).map(\.spent), [20, 0, 100])
        XCTAssertEqual(groups[0].buckets[0].resetTime, "2026-12-17T21:41:57Z")
        XCTAssertNil(groups[0].buckets[1].resetTime)
        await model.switchAgy(to: "unknown", run: run)
        let reads = await mock.calls
        XCTAssertEqual(reads, [.list, .usage("default"), .usage("work")])
        await model.switchAgy(to: "work", run: run)
        await model.agyRead?.value
        let all = await mock.calls
        XCTAssertEqual(all, reads + [.select("work"), .list, .usage("work")])
        XCTAssertEqual(model.agy.list?.active, "work")
        XCTAssertNil(model.inspected)
        XCTAssertEqual(model.switchPhase, .idle)
    }

    func testSwitchExitZeroStillRequiresSelectionReadBack() async {
        let mock = MockAgy()
        let model = StatusModel(preview: nil, tab: .gemini)
        let run: AgyRunner = { command in
            if command == .select("work") { return Data() }
            return await mock.run(command)
        }
        model.readAgy(inspect: "work", run: run)
        await model.agyRead?.value
        await model.switchAgy(to: "work", run: run)
        await model.agyRead?.value
        XCTAssertEqual(model.agy.list?.active, "default")
        XCTAssertEqual(model.agy.inspected, "work")
        XCTAssertTrue(model.lastCommandError?.contains("default") == true)
        XCTAssertTrue(model.lastCommandError?.contains("work") == true)
    }

    func testLoginIsNewOnlyAndDoesNotSelectAccount() async {
        let mock = MockAgy()
        let run: AgyRunner = { await mock.run($0) }
        let model = StatusModel(preview: nil, tab: .gemini)
        model.readAgy(run: run)
        await model.agyRead?.value
        for invalid in ["", "DeFaUlT", "WORK", "../other", "-x", "a b", "K"] {
            await model.addAgy(invalid, run: run)
        }
        await model.addAgy(" Team+2 ", run: run)
        await model.agyRead?.value
        let calls = await mock.calls
        XCTAssertEqual(calls, [.list, .usage("default"), .add("team+2"), .list, .usage("team+2")])
        XCTAssertEqual(model.agy.inspected, "team+2")
        XCTAssertEqual(model.agy.list?.active, "default")
        XCTAssertNil(model.loginInFlight)
    }

    func testLateResponseCannotReplaceAnotherProfilesQuota() async {
        let mock = MockAgy()
        let model = StatusModel(preview: nil, tab: .gemini)
        let (started, signal) = AsyncStream<Void>.makeStream()
        model.readAgy { command in
            if command == .usage("default") {
                signal.finish()
                // Like a running subprocess, the response returns despite cancellation.
                try? await Task.sleep(for: .seconds(10))
                return nil
            }
            return await mock.run(command)
        }
        let first = model.agyRead
        for await _ in started {}
        model.readAgy(inspect: "work", reload: false) { await mock.run($0) }
        await model.agyRead?.value
        await first?.value
        XCTAssertEqual(model.agy.inspected, "work")
        XCTAssertNotNil(model.agy.usage)
    }

    func testUnavailableUsageAndRefusedSwitchNeverShowStaleSuccess() async {
        let mock = MockAgy()
        let run: AgyRunner = { await mock.run($0) }
        let model = StatusModel(preview: nil, tab: .gemini)
        model.readAgy(run: run)
        await model.agyRead?.value
        await mock.failCommands()
        model.readAgy(inspect: "work", reload: false, run: run)
        await model.agyRead?.value
        XCTAssertNil(model.agy.usage)
        XCTAssertFalse(model.agy.loading)
        await model.switchAgy(to: "work", run: run)
        await model.agyRead?.value
        XCTAssertEqual(model.agy.list?.active, "default")
        XCTAssertNotNil(model.lastCommandError)
        model.readAgy { _ in Data(#"{"active":"-x","profiles":["default","-x"]}"#.utf8) }
        await model.agyRead?.value
        XCTAssertNil(model.agy.list)
        XCTAssertNil(model.agy.inspected)
    }
}
