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
    @State private var image: String?
    @State private var loadingPhoto = false
    @State private var busy = false

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Text("New story").font(.headline)
                Spacer()
                Text("24h").font(.caption.monospacedDigit())
            }
            StoryCanvas(payload: Payload(type: "story", value: caption, image: image, theme: theme),
                        showsPlaceholder: true)
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .overlay(alignment: .bottomTrailing) {
                    if image != nil {
                        Button { selection = nil; image = nil } label: {
                            Image(systemName: "trash").padding(12)
                                .background(.black.opacity(0.55), in: Circle())
                        }.accessibilityLabel("Remove photo").padding(12)
                    }
                }
            TextField("Write a caption…", text: $caption, axis: .vertical)
                .lineLimit(1...3).padding(12)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("storyCaption")
            HStack {
                PhotosPicker(selection: $selection, matching: .images) {
                    Label(image == nil ? "Photo" : "Change photo", systemImage: "photo")
                }
                Spacer()
                Picker("Card color", selection: $theme) {
                    Text("Blue").tag("blue")
                    Text("Midnight").tag("ink")
                    Text("Indigo").tag("violet")
                }.tint(.white)
            }.font(.subheadline)
            Button {
                let payload = Payload(type: "story", value: caption, image: image, theme: theme)
                busy = true
                store.perform {
                    defer { busy = false }
                    try await store.share(payload)
                    dismiss()
                }
            } label: {
                if busy { ProgressView().tint(.white) }
                else { Label("Share story", systemImage: "arrow.up.right") }
            }
            .buttonStyle(PrimaryButton())
            .disabled(busy || loadingPhoto || caption.count > 500 ||
                      (image == nil && caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
        .padding(18)
        .foregroundStyle(.white)
        .background(Palette.ink.ignoresSafeArea())
        .task(id: selection) {
            guard let item = selection else { loadingPhoto = false; return }
            loadingPhoto = true
            defer { if item == selection { loadingPhoto = false } }
            do {
                let prepared = try await photo(item, size: 1300)
                if !Task.isCancelled, item == selection { image = prepared }
            } catch {
                if !Task.isCancelled { store.error = error.localizedDescription }
            }
        }
    }
}

private struct StoryCanvas: View {
    let payload: Payload?
    var showsPlaceholder = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                LinearGradient(colors: [color, Palette.ink], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let image = imageFromPhoto(payload?.image) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                if let caption = payload?.value, !caption.isEmpty {
                    if payload?.image != nil {
                        VStack {
                            Spacer()
                            Text(caption).font(.body.weight(.semibold)).multilineTextAlignment(.center)
                                .padding(10).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                                .padding(.horizontal, 16).padding(.bottom, 22)
                        }
                    } else {
                        Text(caption).font(.title2.bold()).multilineTextAlignment(.center)
                            .minimumScaleFactor(0.45).padding(24)
                    }
                } else if payload == nil || (showsPlaceholder && payload?.image == nil) {
                    Text(payload == nil ? "Story unavailable" : "Your story preview")
                        .font(.headline).foregroundStyle(.white.opacity(0.75))
                }
            }
        }.foregroundStyle(.white)
    }

    private var color: Color {
        switch payload?.theme {
        case "ink": .gray
        case "violet": .indigo
        default: Palette.blue
        }
    }
}

struct StoryScreen: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let stories: [Story]
    @State private var index: Int
    @State private var payload: Payload?
    @State private var progress = 0.0
    @State private var holding = false
    @State private var manuallyPaused = false
    @State private var confirmDelete = false
    @State private var deleting = false

    init(stories: [Story], start: String) {
        self.stories = stories
        _index = State(initialValue: stories.firstIndex { $0.id == start } ?? 0)
    }

    private var story: Story? { stories.indices.contains(index) ? stories[index] : nil }
    private var paused: Bool { holding || manuallyPaused || confirmDelete || deleting || scenePhase != .active }

    var body: some View {
        VStack(spacing: 10) {
            progressBar
            HStack(spacing: 10) {
                if let story {
                    MemberAvatar(member: store.member(story.from), size: 34)
                    Text(store.member(story.from)?.name ?? "Member").font(.subheadline.bold())
                }
                Spacer()
                Button { manuallyPaused.toggle() } label: {
                    Image(systemName: manuallyPaused ? "play.fill" : "pause.fill")
                }.accessibilityLabel(manuallyPaused ? "Play story" : "Pause story")
                if story?.from == store.user?.id {
                    Button { confirmDelete = true } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("Story options")
                }
                Button { dismiss() } label: { Image(systemName: "xmark").font(.headline) }
                    .accessibilityLabel("Close stories")
            }
            .buttonStyle(.borderless).tint(.white)
            ZStack {
                StoryCanvas(payload: payload)
                HStack(spacing: 0) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { move(-1) }
                        .accessibilityLabel("Previous story").accessibilityAddTraits(.isButton)
                        .accessibilityAction { move(-1) }
                    Color.clear.contentShape(Rectangle()).onTapGesture { move(1) }
                        .accessibilityLabel("Next story").accessibilityAddTraits(.isButton)
                        .accessibilityAction { move(1) }
                }
                .simultaneousGesture(DragGesture(minimumDistance: 35).onEnded { value in
                    if value.translation.height > abs(value.translation.width) && value.translation.height > 70 {
                        dismiss()
                    }
                })
                .onLongPressGesture(minimumDuration: 0.25, pressing: { holding = $0 }, perform: {})
            }
            .clipShape(RoundedRectangle(cornerRadius: 22))
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .foregroundStyle(.white).background(Palette.ink.ignoresSafeArea())
        .task(id: index) {
            progress = 0
            guard let story else { return }
            payload = try? store.read(story)
            let duration = payload?.image != nil && (payload?.value ?? "").count < 80 ? 6.0 : 10.0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                if paused { continue }
                progress = min(1, progress + 0.05 / duration)
                if progress >= 1 { move(1); return }
            }
        }
        .confirmationDialog("Story options", isPresented: $confirmDelete) {
            Button("Delete story", role: .destructive) {
                guard let story else { return }
                deleting = true
                store.perform {
                    defer { deleting = false }
                    try await store.delete(story)
                    dismiss()
                }
            }
        }
    }

    private var progressBar: some View {
        HStack(spacing: 4) {
            if let owner = story?.from {
                ForEach(stories.indices.filter { stories[$0].from == owner }, id: \.self) { slot in
                    GeometryReader { geometry in
                        Capsule().fill(.white.opacity(0.24))
                            .overlay(alignment: .leading) {
                                Capsule().fill(.white).frame(
                                    width: geometry.size.width * (slot < index ? 1 : slot == index ? progress : 0)
                                )
                            }
                    }.frame(height: 3)
                }
            }
        }.accessibilityHidden(true)
    }

    private func move(_ step: Int) {
        let next = index + step
        if stories.indices.contains(next) { index = next }
        else if step > 0 { dismiss() }
        else { progress = 0 }
    }
}

struct CallPresentation: ViewModifier {
    @ObservedObject var calls: CallController
    @EnvironmentObject private var store: ChatStore
    @State private var minimized = false

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let call = calls.active, minimized {
                Button { minimized = false } label: {
                    Label("\(call.title) · \(calls.status)", systemImage: "phone.fill")
                        .font(.subheadline.bold()).padding(12)
                        .background(.regularMaterial, in: Capsule())
                }.padding(8)
                .accessibilityLabel("Return to call")
            } else if calls.connecting, calls.active == nil, calls.incoming == nil {
                HStack {
                    ProgressView()
                    Text("Connecting…").font(.subheadline.bold())
                }.padding(12).background(.regularMaterial, in: Capsule()).padding(8)
            } else if let call = calls.incoming {
                VStack(alignment: .leading, spacing: 10) {
                    Label("\(call.video ? "Video" : "Audio") call from \(calls.displayName?(call.inviter) ?? "Member")", systemImage: "video.fill")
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
        .onChange(of: calls.active?.id) { _, _ in minimized = false }
        .sheet(item: Binding(get: { minimized ? nil : calls.active }, set: { _ in })) { room in
            CallScreen(calls: calls, room: room, minimize: { minimized = true })
                .environmentObject(store)
                .interactiveDismissDisabled()
        }
    }
}

struct CallScreen: View {
    @ObservedObject var calls: CallController
    @EnvironmentObject private var store: ChatStore
    let room: CallRoom
    let minimize: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                BrandMark(size: 37)
                VStack(alignment: .leading) {
                    Text(room.title).font(.title3.bold())
                    Text(calls.status).font(.caption).foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                Button { calls.soundsEnabled.toggle() } label: {
                    Image(systemName: calls.soundsEnabled ? "speaker.wave.2" : "speaker.slash")
                }.accessibilityLabel(calls.soundsEnabled ? "Mute call tones" : "Enable call tones")
                Button(action: minimize) { Image(systemName: "chevron.down") }
                    .accessibilityLabel("Minimize call")
            }
            .buttonStyle(.borderless).tint(.white)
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
                control(calls.cameraOff ? "video.slash" : "video", calls.cameraOff ? "Video on" : "Video off") {
                    store.perform { try await calls.toggleCamera() }
                }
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
