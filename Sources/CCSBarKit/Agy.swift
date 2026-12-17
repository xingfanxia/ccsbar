import Foundation

enum AgyCommand: Equatable, Sendable {
    case list, usage(String), select(String), add(String)

    var arguments: [String] {
        switch self {
        case .list: ["agy", "list", "--json"]
        case .usage(let name): ["agy", "usage", name, "--json"]
        case .select(let name): ["agy", "switch", name]
        case .add(let name): ["login", name, "--agy", "--new"]
        }
    }
}

struct AgyProfiles: Decodable {
    let active: String
    let profiles: [String]

    // The agy namespace is independent of the daemon's profile and command names.
    static func validName(_ name: String) -> Bool {
        name.range(of: #"\A[a-zA-Z0-9_@+][a-zA-Z0-9_@+.\-]*\z"#, options: .regularExpression) != nil
    }

    func addError(_ name: String) -> String? {
        guard Self.validName(name) else {
            return "Use letters, digits, _, @, +, . or -. Start with a character other than . or -."
        }
        if name.lowercased() == "default" { return "The default profile belongs to plain agy." }
        if profiles.contains(name.lowercased()) { return "This Gemini profile already exists." }
        return nil
    }
}

struct AgyUsage: Decodable {
    struct Group: Decodable {
        let name: String
        let buckets: [Bucket]
    }
    struct Bucket: Decodable {
        let window: String
        let remainingFraction: Double
        let resetTime: String?

        enum CodingKeys: String, CodingKey {
            case window, remainingFraction = "remaining_fraction", resetTime = "reset_time"
        }

        // UsageBar takes spend even when it displays remaining capacity.
        var spent: Double { 100 - 100 * remainingFraction }
    }
    let groups: [Group]

    // Third-party models have their own limits. Never substitute those for
    // Gemini, even when agy returns them first.
    var gemini: Group? {
        groups.first { $0.name.lowercased().split(separator: " ").first == "gemini" }
    }

    var weekly: Double? { gemini?.buckets.first { $0.window == "weekly" }?.spent }
    var fiveHour: Double? { gemini?.buckets.first { $0.window == "5h" }?.spent }
}

struct AgyState {
    struct Reading {
        let usage: AgyUsage
        let fetchedAt: Date
    }

    var list: AgyProfiles?
    var inspected: String?
    var readings: [String: Reading] = [:]
    var loading = false
    var switching = false

    var usage: AgyUsage? { inspected.flatMap { readings[$0]?.usage } }
    var activeUsage: AgyUsage? { list.flatMap { readings[$0.active]?.usage } }

    func pool(activeOnly: Bool) -> (spent: Double?, count: Int) {
        guard let list else { return (nil, 0) }
        let names = activeOnly ? [list.active] : list.profiles
        let values = names.compactMap { name -> Double? in
            guard let usage = readings[name]?.usage else { return nil }
            return usage.weekly ?? usage.fiveHour
        }
        guard !values.isEmpty else { return (nil, 0) }
        return (values.reduce(0, +) / Double(values.count), values.count)
    }
}

typealias AgyRunner = @Sendable (AgyCommand) async -> Data?

enum AgyRefresh {
    case panel
    case manual
    case menu(activeOnly: Bool)
}

extension StatusModel {
    private static let agyInterval: TimeInterval = 120

    // Share the existing four-second heartbeat. Reading a quota can take
    // several seconds, so only one pass runs at a time, even on wake.
    func pollAgy(now: Date = Date(), activeOnly: Bool, run: @escaping AgyRunner = DaemonClient.runAgy) {
        guard agyRead == nil, loginInFlight == nil, !agy.switching else { return }
        if let last = lastAgyPoll, last.activeOnly == activeOnly,
           (0..<Self.agyInterval).contains(now.timeIntervalSince(last.date)) { return }
        lastAgyPoll = (now, activeOnly)
        readAgy(mode: .menu(activeOnly: activeOnly), run: run)
    }

    /// The menu owns these reads. Closing a panel must neither cancel a
    /// pending result nor force the next open to start from an empty screen.
    func readAgy(inspect name: String? = nil, reload: Bool = true, expectingActive: String? = nil,
                 mode: AgyRefresh = .manual, run: @escaping AgyRunner = DaemonClient.runAgy) {
        guard !agy.switching else { return }
        if case .panel = mode, name == nil, agyRead != nil { return }
        agyRead?.cancel()
        agy.loading = true
        agyRead = Task {
            defer {
                if !Task.isCancelled {
                    agy.loading = false
                    agyRead = nil
                }
            }
            guard !Task.isCancelled else { return }
            let previousActive = agy.list?.active
            if reload {
                let data = await run(.list)
                guard !Task.isCancelled else { return }
                agy.list = data.flatMap { try? JSONDecoder().decode(AgyProfiles.self, from: $0) }
            }
            guard let list = agy.list, list.profiles.contains(list.active),
                  list.profiles.allSatisfy(AgyProfiles.validName),
                  Set(list.profiles).count == list.profiles.count else {
                agy = AgyState()
                if let expectingActive {
                    showError("Couldn’t verify the switch to \(expectingActive). Check clauth agy list in Terminal.")
                }
                return
            }
            if let expectingActive, list.active != expectingActive {
                showError("Gemini has \(list.active) selected. Switch to \(expectingActive) again to use it.")
            }
            let now = Date()
            agy.readings = agy.readings.filter {
                list.profiles.contains($0.key) && (0..<Self.agyInterval * 2).contains(now.timeIntervalSince($0.value.fetchedAt))
            }
            var target = name.flatMap { list.profiles.contains($0) ? $0 : nil } ?? list.active
            var others: [String] = []
            switch mode {
            case .menu(let activeOnly):
                if tab == .gemini, let inspected = agy.inspected,
                   inspected != previousActive, list.profiles.contains(inspected) {
                    target = inspected
                }
                others = (activeOnly ? [list.active] : list.profiles).filter { $0 != target }
            case .panel:
                // A click during the first fetch may have interrupted the
                // active account's query. Finish it after the inspected row.
                if target != list.active, agy.activeUsage == nil { others = [list.active] }
            case .manual:
                break
            }
            agy.inspected = target
            for profile in [target] + others {
                guard !Task.isCancelled else { return }
                if case .panel = mode, let sample = agy.readings[profile],
                   now.timeIntervalSince(sample.fetchedAt) < Self.agyInterval {
                    if profile == target { agy.loading = false }
                    continue
                }
                let data = await run(.usage(profile))
                guard !Task.isCancelled else { return }
                let usage = data.flatMap { try? JSONDecoder().decode(AgyUsage.self, from: $0) }
                agy.readings[profile] = usage.map { .init(usage: $0, fetchedAt: Date()) }
                if profile == target { agy.loading = false }
            }
        }
    }

    func switchAgy(to name: String, run: @escaping AgyRunner = DaemonClient.runAgy) async {
        guard tab == .gemini, !agy.switching, loginInFlight == nil, let list = agy.list, list.profiles.contains(name),
              name == agy.inspected, name != list.active else { return }
        agyRead?.cancel()
        agy.switching = true
        let result = await run(.select(name))
        agy.switching = false
        if result == nil { showError("Couldn’t select \(name). Check clauth agy status \(name) in Terminal.") }
        // The CLI owns the selection. Never assume a switch landed from the exit code.
        readAgy(inspect: name, expectingActive: result == nil ? nil : name, run: run)
    }

    func addAgy(_ input: String, run: @escaping AgyRunner = DaemonClient.runAgy) async {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard tab == .gemini, loginInFlight == nil, !agy.switching, let list = agy.list,
              list.addError(trimmed) == nil else { return }
        let name = trimmed.lowercased()
        loginInFlight = LoginFlight(name: "Gemini (\(name))", mode: .browser)
        let result = await run(.add(name))
        loginInFlight = nil
        guard result != nil else {
            showError("Couldn’t sign in. Try clauth login \(name) --agy --new in Terminal.")
            return
        }
        showNotice("Added \(name) to Gemini. Select it to use it in a new clauth agy session.")
        readAgy(inspect: name, run: run)
    }
}
