import CrewbaseMobileKit
import SwiftUI
import UserNotifications

/// Needs You (board M3): Allow cards first, then finished tasks and unread replies.
struct NeedsYouView: View {
    @Environment(MobileStore.self) private var store
    var onOpen: (ChatTarget) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Needs You").font(.system(size: 32, weight: .bold)).accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                let allows = store.needsYou.filter { $0.kind == .command || $0.kind == .computer }
                let others = store.needsYou.filter { $0.kind == .task || $0.kind == .reply }
                if allows.isEmpty, others.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle").font(.system(size: 34)).foregroundStyle(Theme.accent)
                        Text("All Caught Up").font(.system(size: 17, weight: .semibold))
                        Text("Allow cards, finished tasks and replies you haven’t read show here.")
                            .font(.system(size: 13.5)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 80)
                }
                ForEach(allows) { item in AllowCard(item: item) }
                if !others.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(others.enumerated()), id: \.element.id) { i, item in
                            if i > 0 { Rectangle().fill(Theme.line).frame(height: 1) }
                            Button {
                                store.command(.dismissNeedsYou(id: item.id))
                                onOpen(.agent(agentId: item.agentId, threadId: item.threadId ?? store.agent(item.agentId)?.mainThreadId))
                            } label: {
                                HStack(spacing: 10) {
                                    if item.kind == .task {
                                        Image(systemName: "checkmark").foregroundStyle(Theme.success).frame(width: 18)
                                    } else {
                                        StatusDot(color: Theme.accent).frame(width: 18)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title).font(.system(size: 14.5)).foregroundStyle(Theme.text)
                                        Text(item.detail).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(2)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.faint)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 11)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.border))
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.bg)
    }
}

/// Settings on the phone (board M4): the Mac, notifications, unpair.
struct PhoneSettingsView: View {
    @Environment(MobileStore.self) private var store
    @State private var confirmUnpair = false
    @State private var notificationsAllowed = true

    var body: some View {
        @Bindable var store = store
        List {
            Section(String(localized: "Your Mac")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.macName)
                        Text(connectionText).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    StatusDot(color: store.macOnline ? Theme.success : Theme.faint)
                }
                Toggle(String(localized: "Prefer Same Wi‑Fi"), isOn: $store.preferLAN).tint(Theme.accent)
            }
            .listRowBackground(Theme.card)
            Section {
                Toggle(String(localized: "Replies"), isOn: $store.pushPrefs.replies).tint(Theme.accent)
                Toggle(String(localized: "Needs You"), isOn: $store.pushPrefs.needsYou).tint(Theme.accent)
                Toggle(String(localized: "Finished Tasks"), isOn: $store.pushPrefs.tasks).tint(Theme.accent)
                if !notificationsAllowed {
                    Button(String(localized: "Turn On Notifications in Settings")) {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .foregroundStyle(Theme.accentText)
                }
            } header: {
                Text("Notifications")
            } footer: {
                Text("Pushes never include message text. Each agent’s Notify Me setting on the Mac also applies.")
            }
            .listRowBackground(Theme.card)
            Section(String(localized: "This Device")) {
                Button(String(localized: "Unpair This \(UIDevice.current.model)"), role: .destructive) { confirmUnpair = true }
            }
            .listRowBackground(Theme.card)
            Section {
                Text("Crewbase \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
            .listRowBackground(Color.clear)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle(String(localized: "Settings"))
        .confirmationDialog(String(localized: "Unpair from \(store.macName)?"), isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button(String(localized: "Unpair"), role: .destructive) { store.unpair() }
        } message: {
            Text("This device forgets your Mac. Remove it on the Mac too, in Settings › Mobile.")
        }
        .task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notificationsAllowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        }
    }

    private var connectionText: String {
        switch store.link {
        case .lan: String(localized: "Connected on the same Wi‑Fi · Encrypted")
        case .relay: store.macOnline ? String(localized: "Connected through the relay · Encrypted") : String(localized: "Offline")
        case .connecting: String(localized: "Connecting…")
        case .none: String(localized: "Offline")
        }
    }
}

/// New Channel: a name, a space and 2 to 8 members.
struct NewChannelSheet: View {
    @Environment(MobileStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var spaceId: String?
    @State private var members: [String] = []
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(String(localized: "Channel Name"), text: $name).textInputAutocapitalization(.never)
                    Picker(String(localized: "Space"), selection: $spaceId) {
                        Text("Personal").tag(String?.none)
                        ForEach(store.snapshot?.spaces ?? []) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                .listRowBackground(Theme.card)
                Section {
                    ForEach(store.snapshot?.agents ?? []) { agent in
                        Button {
                            if let i = members.firstIndex(of: agent.id) { members.remove(at: i) } else { members.append(agent.id) }
                        } label: {
                            HStack(spacing: 10) {
                                LetterTile(name: agent.name, color: agent.color, size: 30)
                                Text(agent.name).foregroundStyle(Theme.text)
                                Spacer()
                                if let i = members.firstIndex(of: agent.id) {
                                    Text(i == 0 ? String(localized: "Lead") : "").font(.system(size: 12)).foregroundStyle(Theme.muted)
                                    Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                }
                            }
                        }
                        .accessibilityAddTraits(members.contains(agent.id) ? .isSelected : [])
                    }
                } header: {
                    Text("Members")
                } footer: {
                    Text("Pick 2 to 8 agents. The first one leads.")
                }
                .listRowBackground(Theme.card)
                if let error { Text(error).foregroundStyle(Theme.error).listRowBackground(Color.clear) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(String(localized: "New Channel"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Create")) {
                        store.command(.createChannel(name: name, spaceId: spaceId, memberIds: members)) { ok, message, _ in
                            if ok {
                                dismiss()
                                if let id = message { store.open(.channel(id)) }
                            } else {
                                error = message
                            }
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || !(2...8).contains(members.count))
                }
            }
            .onAppear { spaceId = store.spaceFilter == "personal" ? nil : store.spaceFilter }
        }
    }
}

/// A channel's members and lead, changed on the Mac with `updateMembers`.
struct ChannelMembersSheet: View {
    let channel: MChannel
    @Environment(MobileStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var members: [String] = []
    @State private var leadId: String?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.snapshot?.agents ?? []) { agent in
                        let isMember = members.contains(agent.id)
                        HStack(spacing: 10) {
                            Button {
                                if let i = members.firstIndex(of: agent.id) {
                                    members.remove(at: i)
                                    if leadId == agent.id { leadId = members.first }
                                } else {
                                    members.append(agent.id)
                                    if leadId == nil { leadId = agent.id }
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: isMember ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isMember ? Theme.accent : Theme.faint)
                                    LetterTile(name: agent.name, color: agent.color, size: 30)
                                    Text(agent.name).foregroundStyle(Theme.text)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isMember ? .isSelected : [])
                            Spacer()
                            if isMember {
                                Button(leadId == agent.id ? String(localized: "Lead") : String(localized: "Make Lead")) {
                                    leadId = agent.id
                                }
                                .font(.system(size: 13, weight: leadId == agent.id ? .semibold : .regular))
                                .foregroundStyle(leadId == agent.id ? Theme.accent : Theme.muted)
                                .buttonStyle(.plain)
                                .disabled(leadId == agent.id)
                            }
                        }
                    }
                } header: {
                    Text("Members")
                } footer: {
                    Text("Pick 2 to 8 agents. The lead answers messages that don't name anyone.")
                }
                .listRowBackground(Theme.card)
                if let error { Text(error).foregroundStyle(Theme.error).listRowBackground(Color.clear) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(String(localized: "Members"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save")) { save() }
                        .disabled(saving || !(2...8).contains(members.count) || leadId == nil)
                }
            }
            .onAppear {
                members = channel.memberIds
                leadId = channel.leadId ?? channel.memberIds.first
            }
        }
    }

    private func save() {
        let add = members.filter { !channel.memberIds.contains($0) }
        let remove = channel.memberIds.filter { !members.contains($0) }
        let lead = leadId == channel.leadId ? nil : leadId
        guard !add.isEmpty || !remove.isEmpty || lead != nil else { dismiss(); return }
        saving = true
        store.command(.updateMembers(channelId: channel.id, add: add, remove: remove, leadId: lead)) { ok, message, _ in
            saving = false
            if ok { dismiss() } else { error = message ?? String(localized: "Couldn't update the members.") }
        }
    }
}

/// Add Agent from the Mac's templates.
struct AddAgentSheet: View {
    @Environment(MobileStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var spaceId: String?
    @State private var adding: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(String(localized: "Space"), selection: $spaceId) {
                        Text("Personal").tag(String?.none)
                        ForEach(store.snapshot?.spaces ?? []) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                .listRowBackground(Theme.card)
                Section(String(localized: "Templates")) {
                    ForEach(store.snapshot?.templates ?? []) { template in
                        Button {
                            adding = template.key
                            store.command(.addAgentFromTemplate(key: template.key, spaceId: spaceId)) { ok, _, _ in
                                adding = nil
                                if ok { dismiss() }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                LetterTile(name: template.name, color: template.color, size: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(template.name).foregroundStyle(Theme.text)
                                    Text(template.title).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
                                }
                                Spacer()
                                if adding == template.key { ProgressView() }
                            }
                        }
                        .disabled(adding != nil)
                    }
                }
                .listRowBackground(Theme.card)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(String(localized: "Add Agent"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(String(localized: "Cancel")) { dismiss() } } }
            .onAppear { spaceId = store.spaceFilter == "personal" ? nil : store.spaceFilter }
        }
    }
}
