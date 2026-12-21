import PhotosUI
import SwiftUI

struct InboxScreen: View {
    @EnvironmentObject private var store: ChatStore
    @State private var path: [Conversation] = []
    @State private var query = ""
    @State private var section = "Chats"
    @State private var sheet: InboxSheet?

    private enum InboxSheet: String, Identifiable {
        case compose, settings, story, familyMap, garage
        var id: String { rawValue }
    }
    @State private var viewing: Story?
    @State private var removing: Conversation?
    @State private var confirmsRemoval = false

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    Picker("View", selection: $section) {
                        Text("Chats").tag("Chats")
                        Text("People").tag("People")
                    }.pickerStyle(.segmented)
                    if section == "Chats" && query.isEmpty { storyStrip }
                    if section == "Chats" { recent }
                    if section == "People" || !query.isEmpty { directory }
                }
                .padding(.horizontal, 18).padding(.vertical, 13)
            }
            .background(.white)
            .navigationTitle("Messages")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search chats or people")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { sheet = .settings } label: { MemberAvatar(member: store.user, size: 32) }
                        .accessibilityLabel("Settings")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button("Family Map", systemImage: "map") { sheet = .familyMap }
                        Button("Garage", systemImage: "steeringwheel") { sheet = .garage }
                    } label: { Image(systemName: "square.grid.2x2") }
                        .accessibilityLabel("Family tools")
                    Button { sheet = .compose } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("New conversation")
                }
            }
            .navigationDestination(for: Conversation.self) { ConversationScreen(chat: $0) }
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .compose: NewConversation()
            case .settings: SettingsScreen()
            case .story: NewStoryScreen()
            case .familyMap: FamilyMapScreen(tracker: store.journeys)
            case .garage: GarageScreen(tracker: store.journeys)
            }
        }
        .fullScreenCover(item: $viewing) { story in
            let grouped = Dictionary(grouping: store.stories, by: \.from)
            let authors = store.stories.map(\.from).reduce(into: [String]()) { order, id in
                if !order.contains(id) { order.append(id) }
            }
            StoryScreen(stories: authors.flatMap { grouped[$0] ?? [] }, start: story.id)
        }
        .onChange(of: store.selected) { _, chat in
            if let chat, path.last?.id != chat.id { path = [chat] }
        }
        .onChange(of: path) { _, current in
            if store.selected?.id != current.last?.id { store.selected = current.last }
        }
        .confirmationDialog("Delete this chat?", isPresented: $confirmsRemoval, titleVisibility: .visible,
                            presenting: removing) { chat in
            Button("Delete chat for me", role: .destructive) {
                store.perform { try await store.deleteChat(chat) }
            }
        } message: { _ in
            Text("This removes the history from your account. New messages can bring the chat back.")
        }
        .modifier(CallPresentation(calls: store.calls))
    }

    private var storyStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            caption("Stories")
            ScrollView(.horizontal) {
                HStack(spacing: 17) {
                    Button { sheet = .story } label: {
                        StoryChip(label: "Add story") {
                            Image(systemName: "plus").font(.system(size: 19, weight: .medium))
                                .frame(width: 50, height: 50)
                                .background(Palette.wash, in: Circle())
                        }
                    }
                    ForEach(store.stories.reduce(into: [Story]()) { result, story in
                        if !result.contains(where: { $0.from == story.from }) { result.append(story) }
                    }) { story in
                        Button { viewing = story } label: {
                            StoryChip(label: story.from == store.user?.id ? "Your story" :
                                        String(store.member(story.from)?.name.split(separator: " ").first ?? "Member")) {
                                MemberAvatar(member: store.member(story.from), size: 44)
                                    .padding(3).overlay { Circle().strokeBorder(Palette.blue, lineWidth: 2) }
                            }
                        }
                    }
                }.padding(.vertical, 3)
            }.scrollIndicators(.hidden)
            Divider()
        }
    }

    private var recent: some View {
        let chats = store.chats.filter { chat in
            query.isEmpty || store.title(chat).localizedCaseInsensitiveContains(query)
        }
        return VStack(alignment: .leading, spacing: 9) {
            caption("Recent chats")
            if chats.isEmpty && query.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Image(systemName: "bubble.left.and.bubble.right").font(.title2).foregroundStyle(Palette.blue)
                    Text("Your private conversations").font(.headline)
                    Text("Start a chat with someone in your circle.").font(.subheadline).foregroundStyle(Palette.muted)
                    Button("New conversation") { sheet = .compose }.font(.subheadline.weight(.semibold))
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(17).background(Palette.wash, in: RoundedRectangle(cornerRadius: 16))
            }
            ForEach(chats) { chat in
                NavigationLink(value: chat) {
                    HStack(spacing: 12) {
                        MemberAvatar(member: store.peer(chat), group: !chat.name.isEmpty)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(store.title(chat)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                            Text(preview(store.previews[chat.id]?.payload))
                                .font(.footnote).foregroundStyle(Palette.muted).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if let last = store.previews[chat.id] {
                            Text(last.message.date, style: .time).font(.caption2).foregroundStyle(Palette.muted)
                        }
                    }.padding(10).background(Palette.wash, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
                .contextMenu {
                    Button("Delete chat for me", systemImage: "trash", role: .destructive) {
                        removing = chat
                        confirmsRemoval = true
                    }
                }
                .accessibilityIdentifier("chat-\(store.title(chat))")
            }
        }
    }

    private var directory: some View {
        let people = store.users.filter { member in
            member.id != store.user?.id && (query.isEmpty || member.name.localizedCaseInsensitiveContains(query)
                                           || member.id.localizedCaseInsensitiveContains(query))
        }
        return VStack(alignment: .leading, spacing: 8) {
            caption("Circle members")
            ForEach(people) { member in
                Button { store.perform { try await store.create([member.id]) } } label: {
                    HStack {
                        MemberAvatar(member: member)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(member.name).foregroundStyle(Palette.ink).font(.subheadline.weight(.semibold))
                            HStack(spacing: 5) {
                                if member.key != nil {
                                    Circle().fill(member.online == true ? .green : .gray).frame(width: 7, height: 7)
                                }
                                Text(member.key == nil ? "Invitation pending" : store.family[member.id]?.driving == true
                                     ? "Driving" : member.online == true ? "Online" : "Offline")
                            }.foregroundStyle(Palette.muted).font(.caption)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Palette.muted).font(.caption)
                    }.padding(.vertical, 5).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("member-\(member.id)")
            }
        }
    }

    private func caption(_ value: String) -> some View {
        Text(value.uppercased()).font(.caption2.weight(.bold)).tracking(1.25).foregroundStyle(Palette.muted)
            .accessibilityAddTraits(.isHeader)
    }

    private func preview(_ payload: Payload?) -> String {
        switch payload?.type {
        case "text", "sticker": payload?.value ?? "Private conversation"
        case "poll": payload?.value.map { "Poll · " + $0 } ?? "Poll"
        case "file": "Attachment"
        case "voice": "Voice message"
        case "gif": "GIF"
        case "location": "Shared location"
        case "call": payload?.value ?? "Call"
        default: "Private conversation"
        }
    }
}

struct StoryChip<Badge: View>: View {
    let label: String
    @ViewBuilder let badge: () -> Badge

    var body: some View {
        VStack(spacing: 6) {
            badge()
            Text(label).font(.caption2.weight(.medium)).foregroundStyle(Palette.muted).lineLimit(1)
        }.frame(width: 57)
    }
}

struct NewConversation: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var group = false
    @State private var name = ""
    @State private var chosen: Set<String> = []
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                Toggle("Group conversation", isOn: $group)
                if group { TextField("Group name", text: $name) }
                Section("Circle members") {
                    ForEach(store.users.filter { $0.id != store.user?.id }) { user in
                        Button {
                            if group {
                                if !chosen.insert(user.id).inserted { chosen.remove(user.id) }
                            } else { create([user.id]) }
                        } label: {
                            HStack {
                                MemberAvatar(member: user, size: 34)
                                Text(user.name).foregroundStyle(Palette.ink)
                                Spacer()
                                if chosen.contains(user.id), group { Image(systemName: "checkmark.circle.fill") }
                            }
                        }.disabled(busy)
                        .accessibilityIdentifier("compose-\(user.id)")
                    }
                }
                if group {
                    Button("Create group") { create(chosen.sorted()) }
                        .disabled(chosen.count < 2 || name.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }
            }.navigationTitle("New conversation")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func create(_ people: [String]) {
        busy = true
        store.perform {
            defer { busy = false }
            try await store.create(people, name: group ? name.trimmingCharacters(in: .whitespaces) : "")
            dismiss()
        }
    }
}
