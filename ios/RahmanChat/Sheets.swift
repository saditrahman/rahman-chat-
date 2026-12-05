import PhotosUI
import SwiftUI

func imageFromPhoto(_ value: String?) -> UIImage? {
    guard let value, value.hasPrefix("data:image/jpeg;base64,"),
          let data = Data(base64Encoded: String(value.dropFirst("data:image/jpeg;base64,".count))) else { return nil }
    return UIImage(data: data)
}

private func photo(_ item: PhotosPickerItem, size: CGFloat) async throws -> String {
    guard let data = try await item.loadTransferable(type: Data.self),
          data.count <= 18_000_000, let image = UIImage(data: data) else {
        throw AppError("Choose a supported photo under 18 MB.")
    }
    let scale = min(1, size / max(image.size.width, image.size.height))
    let dimensions = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let imageData = UIGraphicsImageRenderer(size: dimensions, format: format).jpegData(withCompressionQuality: 0.84) { context in
        UIColor.white.setFill()
        context.fill(CGRect(origin: .zero, size: dimensions))
        image.draw(in: CGRect(origin: .zero, size: dimensions))
    }
    return "data:image/jpeg;base64," + imageData.base64EncodedString()
}

struct SettingsScreen: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var bio = ""
    @State private var selection: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var busy = false
    @State private var password = false

    var body: some View {
        let member = store.user
        NavigationStack {
            Form {
                Section("Profile") {
                    PhotosPicker(selection: $selection, matching: .images) {
                        HStack {
                            if let image {
                                Image(uiImage: image).resizable().scaledToFill().frame(width: 49, height: 49).clipShape(Circle())
                            } else {
                                MemberAvatar(member: member, size: 49)
                            }
                            Text("Choose profile picture")
                        }
                    }
                    TextField("Display name", text: $name)
                    TextField("About", text: $bio)
                    if let email = store.user?.id { LabeledContent("Email", value: email) }
                    Button("Save profile") { save() }
                        .disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 60 || bio.count > 200)
                }
                Section("Account") {
                    Button("Change password") { password = true }
                    Button("Sign out", role: .destructive) { store.perform { try await store.logout(); dismiss() } }
                }
            }
            .navigationTitle("Your settings")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $password) { PasswordScreen() }
            .task {
                name = store.user?.name ?? ""
                bio = store.user?.bio ?? ""
            }
            .onChange(of: selection) { _, value in
                if let value { store.perform { image = imageFromPhoto(try await photo(value, size: 320)) } }
            }
        }
    }

    private func save() {
        busy = true
        store.perform {
            defer { busy = false }
            let avatar: String
            if let selection { avatar = try await photo(selection, size: 320) }
            else { avatar = store.user?.avatar ?? "" }
            try await store.update(ProfileChange(name: name, bio: bio, avatar: avatar))
            dismiss()
        }
    }
}

struct PasswordScreen: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var next = ""
    @State private var confirmation = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                SecureField("Current password", text: $current).textContentType(.password)
                SecureField("New password", text: $next).textContentType(.newPassword)
                SecureField("Confirm new password", text: $confirmation).textContentType(.newPassword)
                Button("Update password") {
                    guard next == confirmation else { store.error = "The new passwords must match."; return }
                    busy = true
                    store.perform {
                        defer { busy = false }
                        try await store.changePassword(from: current, to: next)
                        dismiss()
                    }
                }.disabled(current.isEmpty || next.count < 12 || confirmation.isEmpty || busy)
            }
            .navigationTitle("Change password")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

struct NewStoryScreen: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var caption = ""
    @State private var theme = "blue"
    @State private var selection: PhotosPickerItem?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Write a caption…", text: $caption, axis: .vertical).lineLimit(3...8)
                        .accessibilityIdentifier("storyCaption")
                    PhotosPicker(selection: $selection, matching: .images) {
                        Label(selection == nil ? "Choose a photo" : "Change photo", systemImage: "photo")
                    }
                    Picker("Card color", selection: $theme) {
                        Text("Blue").tag("blue")
                        Text("Midnight").tag("ink")
                        Text("Indigo").tag("violet")
                    }
                } footer: {
                    Text("Stories are visible to active circle members for 24 hours.")
                }
                Button("Share story") {
                    busy = true
                    store.perform {
                        defer { busy = false }
                        var image: String?
                        if let selection { image = try await photo(selection, size: 1300) }
                        try await store.share(Payload(type: "story", value: caption, image: image, theme: theme))
                        dismiss()
                    }
                }.disabled(busy || caption.count > 500 || (selection == nil && caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
            .navigationTitle("Share a story")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

struct StoryScreen: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let stories: [Story]
    let start: String
    @State private var index = 0
    @State private var payload: Payload?
    @State private var confirmDelete = false

    private var story: Story? { stories.indices.contains(index) ? stories[index] : nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 15) {
                VStack(spacing: 16) {
                    HStack(spacing: 4) {
                        ForEach(stories.indices, id: \.self) { n in
                            Capsule().fill(.white.opacity(n <= index ? 1 : 0.35)).frame(height: 3)
                        }
                    }.accessibilityHidden(true)
                    Spacer()
                    if let image = imageFromPhoto(payload?.image) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 380)
                    }
                    if let payload { Text(payload.value ?? "").font(.title2.bold()).multilineTextAlignment(.center) }
                    else { Text("Story unavailable").font(.headline) }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).padding(16)
                .foregroundStyle(.white)
                .background(
                    LinearGradient(colors: [storyColor, Palette.ink], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 22)
                )
                HStack {
                    Button { move(-1) } label: { Label("Previous", systemImage: "chevron.left") }
                        .disabled(index == 0)
                    Spacer()
                    if story?.from == store.user?.id {
                        Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Delete story")
                        Spacer()
                    }
                    Button { move(1) } label: { Label("Next", systemImage: "chevron.right") }
                        .disabled(index >= stories.count - 1)
                }.font(.subheadline)
            }.padding(17)
                .navigationTitle(story.flatMap { store.member($0.from)?.name } ?? "Story")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                .confirmationDialog("Delete this story?", isPresented: $confirmDelete) {
                    Button("Delete", role: .destructive) {
                        if let story { store.perform { try await store.delete(story); dismiss() } }
                    }
                }
                .task {
                    index = stories.firstIndex { $0.id == start } ?? 0
                    update()
                }
        }
    }

    private var storyColor: Color {
        switch payload?.theme {
        case "ink": .gray
        case "violet": .indigo
        default: Palette.blue
        }
    }

    private func move(_ step: Int) {
        guard stories.indices.contains(index + step) else { return }
        index += step
        update()
    }

    private func update() { payload = story.flatMap { try? store.read($0) } }
}

struct CallPresentation: ViewModifier {
    @ObservedObject var calls: CallController
    @EnvironmentObject private var store: ChatStore

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let call = calls.incoming {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Video call from \(calls.displayName?(call.inviter) ?? "Member")", systemImage: "video.fill")
                        .font(.subheadline.bold())
                    HStack {
                        Button("Decline", role: .destructive) { store.perform { try await calls.decline() } }
                            .buttonStyle(.bordered)
                        Button("Join call") { store.perform { try await calls.accept() } }
                            .buttonStyle(.borderedProminent).disabled(calls.connecting)
                            .accessibilityIdentifier("joinCall")
                    }
                }.padding(13).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .shadow(radius: 8, y: 4).padding(12)
            }
        }
        .sheet(item: Binding(get: { calls.active }, set: { _ in })) { room in
            CallScreen(calls: calls, room: room)
                .environmentObject(store)
                .interactiveDismissDisabled()
        }
    }
}

struct CallScreen: View {
    @ObservedObject var calls: CallController
    @EnvironmentObject private var store: ChatStore
    let room: CallRoom

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                BrandMark(size: 37)
                VStack(alignment: .leading) {
                    Text(room.title).font(.title3.bold())
                    Text("Encrypted video call").font(.caption).foregroundStyle(.white.opacity(0.68))
                }
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 9)], spacing: 9) {
                    ForEach(calls.videos.keys.sorted(), id: \.self) { id in
                        ZStack(alignment: .bottomLeading) {
                            RoundedRectangle(cornerRadius: 14).fill(.white.opacity(0.12))
                            if let track = calls.videos[id], id != room.selfID || !calls.cameraOff {
                                VideoTile(track: track).clipShape(RoundedRectangle(cornerRadius: 14))
                            }
                            Text(id == room.selfID ? "You" : calls.displayName?(id) ?? "Member")
                                .font(.caption.bold()).padding(7).background(.black.opacity(0.65), in: Capsule())
                                .padding(6)
                        }.frame(height: 139)
                    }
                }
            }
            HStack {
                control(calls.muted ? "mic.slash" : "mic", calls.muted ? "Unmute" : "Mute") { calls.toggleMute() }
                Spacer()
                control(calls.cameraOff ? "video.slash" : "video", "Camera") { calls.toggleCamera() }
                Spacer()
                control("phone.down.fill", "End call", color: .red) { Task { await calls.finish() } }
                    .accessibilityIdentifier("endCall")
            }
        }
        .padding(22)
        .foregroundStyle(.white)
        .background(Palette.ink.ignoresSafeArea())
    }

    private func control(_ icon: String, _ label: String, color: Color = .white.opacity(0.15),
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                    .frame(width: 51, height: 51).background(color, in: Circle())
                Text(label).font(.caption)
            }.foregroundStyle(.white)
        }.accessibilityLabel(label)
    }
}
