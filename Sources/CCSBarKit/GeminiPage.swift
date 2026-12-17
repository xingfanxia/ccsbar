import SwiftUI

struct GeminiPage: View {
    @ObservedObject var model: StatusModel
    @AppStorage(FleetDisplay.remainingKey) private var showsRemaining = false
    @State private var adding = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var state: AgyState { model.agy }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Antigravity CLI").font(Theme.title)
            Text("Switching applies to new `clauth agy` sessions. Plain `agy` always uses default.")
                .font(Theme.sub).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let list = state.list {
                ViewThatFits(in: .vertical) {
                    profiles(list)
                    ScrollView { profiles(list) }
                }
                .frame(maxHeight: 164)
                if adding {
                    editor(list)
                } else {
                    AddAccountRow(title: "Add Gemini account…",
                                  disabled: model.loginInFlight != nil || state.switching) {
                        draft = ""
                        adding = true
                    }
                    .padding(.horizontal, -10)
                }
                if let name = state.inspected {
                    Divider()
                    HStack {
                        Text(name).font(Theme.title).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if name != list.active {
                            Button {
                                Task { await model.switchAgy(to: name) }
                            } label: {
                                Text(state.switching ? "Switching…" : "Switch to this account")
                                    .font(Theme.sub).fontWeight(.semibold).foregroundStyle(.white)
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(Theme.gemini, in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .disabled(state.switching || model.loginInFlight != nil)
                            .accessibilityLabel("Switch to \(name)")
                            .layoutPriority(1)
                        }
                    }
                    quota(for: name)
                }
            } else if state.loading {
                Text("Loading Gemini accounts…").font(Theme.sub).foregroundStyle(.secondary)
            } else {
                Text("Can’t load Gemini accounts. Install clauth with agy support, then refresh usage.")
                    .font(Theme.sub).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 19).padding(.top, 10)
        .onAppear { if !model.isPreview { model.readAgy(mode: .panel) } }
        .onDisappear {
            // Stop tracking an inspected account when the panel closes.
            // The in-flight result can still populate its own cache entry.
            if !model.isPreview { model.agy.inspected = model.agy.list?.active }
        }
    }

    private func profiles(_ list: AgyProfiles) -> some View {
        VStack(spacing: 2) {
            ForEach(list.profiles, id: \.self) { name in
                let inspected = state.inspected == name
                Button {
                    if !inspected { model.readAgy(inspect: name, reload: false, mode: .panel) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: list.active == name ? "checkmark.circle.fill" : "person.crop.circle")
                            .foregroundStyle(list.active == name ? Color.primary : .secondary)
                            .accessibilityHidden(true)
                        Text(name).font(Theme.body).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if list.active == name {
                            Text("Selected").font(Theme.badge).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 7).padding(.horizontal, 8)
                    .background(inspected ? Color.primary.opacity(0.08) : .clear,
                                in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(state.switching)
                .accessibilityHint("Inspect quota")
                .accessibilityAddTraits(inspected ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private func editor(_ list: AgyProfiles) -> some View {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let error = list.addError(name)
        HStack {
            TextField("New Gemini profile name", text: $draft)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onAppear { focused = true }
                .onSubmit { if error == nil { add(name) } }
            Button("Cancel") { adding = false }
            Button("Sign in…") { add(name) }
                .disabled(error != nil || model.loginInFlight != nil || state.switching)
        }
        if let error, !name.isEmpty {
            Text(error).font(Theme.fine).foregroundStyle(Theme.danger)
        }
    }

    private func add(_ name: String) {
        adding = false
        Task { await model.addAgy(name) }
    }

    @ViewBuilder private func quota(for name: String) -> some View {
        if let usage = state.usage, usage.groups.contains(where: { !$0.buckets.isEmpty }) {
            ViewThatFits(in: .vertical) {
                groups(usage)
                ScrollView { groups(usage) }
            }
            .frame(maxHeight: 260)
        } else if state.loading {
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text("Checking quota…").font(Theme.sub).foregroundStyle(.secondary)
            }
        } else {
            Text(name == "default"
                ? "Quota unavailable. If signed out, run agy login in Terminal, then refresh usage."
                : "Quota unavailable. Check clauth agy usage \(name) in Terminal, then refresh usage.")
                .font(Theme.sub).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func groups(_ usage: AgyUsage) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(usage.groups.indices, id: \.self) { index in
                let group = usage.groups[index]
                VStack(alignment: .leading, spacing: 5) {
                    Text(group.name).font(Theme.sectionLabel)
                    ForEach(group.buckets.indices, id: \.self) { i in
                        let bucket = group.buckets[i]
                        HStack(spacing: 8) {
                            Text(bucket.window == "weekly" ? "Weekly" : bucket.window)
                                .font(Theme.sub).frame(width: 54, alignment: .leading)
                            UsageBar(pct: bucket.spent, color: Theme.usageColor(bucket.spent), remaining: showsRemaining)
                            UsageFigure(pct: bucket.spent, remaining: showsRemaining, font: Theme.body.monospacedDigit())
                                .frame(width: 66, alignment: .trailing)
                            Text(Theme.resetHint(bucket.resetTime) ?? "")
                                .font(Theme.fine).foregroundStyle(.secondary)
                                .frame(width: 126, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }
}
