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
}

struct AgyState {
    var list: AgyProfiles?
    var inspected: String?
    var usage: AgyUsage?
    var loading = false
    var switching = false
}

typealias AgyRunner = @Sendable (AgyCommand) async -> Data?

extension StatusModel {
    /// Opening and refreshing re-read the roster. A row click only requests that
    /// profile's quota. A late response must never appear under a different name.
    func readAgy(inspect name: String? = nil, reload: Bool = true, expectingActive: String? = nil,
                 run: @escaping AgyRunner = DaemonClient.runAgy) {
        guard tab == .gemini, !agy.switching else { return }
        agyRead?.cancel()
        agy.loading = true
        agy.usage = nil
        if reload { agy.list = nil }
        agyRead = Task {
            guard !Task.isCancelled else { return }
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
            let target = name.flatMap { list.profiles.contains($0) ? $0 : nil } ?? list.active
            agy.inspected = target
            let data = await run(.usage(target))
            guard !Task.isCancelled else { return }
            agy.usage = data.flatMap { try? JSONDecoder().decode(AgyUsage.self, from: $0) }
            agy.loading = false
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
