import AVFoundation
import CoreLocation
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ConversationScreen: View {
    @EnvironmentObject private var store: ChatStore
    let chat: Conversation
    @State private var draft = ""
    @State private var sending = false
    @State private var attach = false
    @State private var stickers = false
    @State private var details = false
    @State private var confirmLocation = false
    @State private var removing: OpenMessage?
    @State private var confirmsRemoval = false
    @State private var creatingPoll = false
    @State private var viewingReactions: OpenMessage?
    @StateObject private var recorder = VoiceRecorder()
    @StateObject private var locator = SingleLocation()

    private var rows: [OpenMessage] { store.histories[chat.id] ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 15) {
                        if rows.count >= 20 {
                            Button("Load earlier messages") { store.perform { try await store.load(chat, earlier: true) } }
                                .font(.footnote)
                        }
                        if rows.isEmpty {
                            ContentUnavailableView("Start the conversation", systemImage: "bubble.left",
                                                   description: Text("Send a message to \(store.title(chat))."))
                        }
                        ForEach(rows) { row in
                            MessageRow(row: row, chat: chat, own: row.message.from == store.user?.id,
                                       member: store.member(row.message.from), receipt: store.receiptStatus[row.id] ?? "Sent")
                                .contextMenu {
                                    if row.payload != nil {
                                        Menu("React", systemImage: "face.smiling") {
                                            ForEach(ChatReaction.allCases, id: \.self) { reaction in
                                                Button("\(reaction.rawValue) \(reaction.title)") {
                                                    store.perform { try await store.react(reaction, to: row, in: chat) }
                                                }
                                            }
                                        }.disabled(store.updatingInteraction(row.id, kind: .reaction))
                                        if !store.interactionValues(row.id, kind: .reaction).isEmpty {
                                            Button("View reactions", systemImage: "person.2") { viewingReactions = row }
                                        }
                                    }
                                    Button("Remove message", systemImage: "trash", role: .destructive) {
                                        removing = row
                                        confirmsRemoval = true
                                    }
                                }
                                .id(row.id)
                                .modifier(ReceiptVisibility { visible in
                                    store.messageVisibility(row, chatID: chat.id, visible: visible)
                                })
                        }
                    }.padding(15)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: rows.last?.id, initial: true) { _, value in
                    if let value { scroll.scrollTo(value, anchor: .bottom) }
                }
            }
            Divider()
            composer
        }
        .background(Palette.wash)
        .navigationTitle(store.title(chat))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let peer = store.peer(chat), peer.key != nil {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text(store.title(chat)).font(.headline).lineLimit(1)
                        let position = store.family[peer.id]
                        let driving = position?.driving == true
                        Text(driving ? position?.drivingLabel ?? "Driving" : peer.online == true ? "Online" : "Offline")
                            .font(.caption2).foregroundStyle(driving || peer.online == true ? .green : Palette.muted)
                    }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button("Audio call", systemImage: "phone") {
                        recorder.cancel()
                        store.perform { try await store.call(chat, video: false) }
                    }
                    Button("Video call", systemImage: "video") {
                        recorder.cancel()
                        store.perform { try await store.call(chat, video: true) }
                    }
                } label: { Image(systemName: "phone.arrow.up.right") }
                    .accessibilityLabel("Start a call")
                Button { details = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel("Conversation info")
            }
        }
        .task(id: chat.id) {
            store.selected = chat
            try? await store.load(chat)
        }
        .task(id: chat.id) {
            while !Task.isCancelled {
                await store.refreshChatInteractions(chat)
                do { try await Task.sleep(for: .milliseconds(1700)) } catch { return }
            }
        }
        .sheet(isPresented: $stickers) { StickerPicker { send($0) } }
        .sheet(isPresented: $creatingPoll) { NewChatPoll(chat: chat) }
        .sheet(item: $viewingReactions) { row in
            ReactionList(target: row.id)
        }
        .sheet(isPresented: $details) { ConversationDetails(chat: chat) }
        .fileImporter(isPresented: $attach, allowedContentTypes: [.item]) { result in
            store.perform {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values.isRegularFile == true, let size = values.fileSize, size <= 3_500_000 else {
                    throw AppError("Choose a file under 3.5 MB.")
                }
                let data = try Data(contentsOf: url)
                try await store.send(Payload(type: "file", name: url.lastPathComponent, data: data.base64EncodedString()), to: chat)
            }
        }
        .confirmationDialog("Share your current location?", isPresented: $confirmLocation, titleVisibility: .visible) {
            Button("Share current location") {
                store.perform {
                    let coordinate = try await locator.fetch()
                    try await store.send(Payload(type: "location", lat: coordinate.latitude, lon: coordinate.longitude), to: chat)
                }
            }
        } message: {
            Text("Your coordinates are sent once to this conversation.")
        }
        .confirmationDialog("Remove this message?", isPresented: $confirmsRemoval, titleVisibility: .visible,
                            presenting: removing) { row in
            Button("Delete for me", role: .destructive) {
                store.perform { try await store.deleteMessage(row, in: chat, forEveryone: false) }
            }
            if row.message.from == store.user?.id {
                Button("Unsend for everyone", role: .destructive) {
                    store.perform { try await store.deleteMessage(row, in: chat, forEveryone: true) }
                }
            }
        }
        .onDisappear { recorder.cancel() }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            HStack(spacing: 9) {
                TextField("Write a message…", text: $draft, axis: .vertical)
                    .lineLimit(1...4).font(.subheadline)
                    .accessibilityIdentifier("messageDraft")
                Button {
                    let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else { return }
                    sending = true
                    store.perform {
                        defer { sending = false }
                        try await store.send(Payload(type: "text", value: value), to: chat)
                        if draft.trimmingCharacters(in: .whitespacesAndNewlines) == value { draft = "" }
                    }
                } label: {
                    Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold))
                        .frame(width: 35, height: 35)
                        .foregroundStyle(.white)
                        .background(Palette.blue, in: RoundedRectangle(cornerRadius: 10))
                }
                .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send message").accessibilityIdentifier("sendMessage")
            }
            .padding(.leading, 11).padding(5)
            .background(.white, in: RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Palette.line) }
            HStack(spacing: 6) {
                tool("paperclip", "Attach file") { attach = true }
                tool("face.smiling", "Stickers and GIFs") { stickers = true }
                tool(recorder.recording ? "stop.circle.fill" : "mic", recorder.recording ? "Send voice recording" : "Record voice message") {
                    store.perform {
                        guard store.calls.active == nil, !store.calls.connecting else {
                            throw AppError("Voice recording is unavailable during a call.")
                        }
                        if recorder.recording {
                            let audio = try recorder.stop()
                            try await store.send(Payload(type: "voice", data: audio.base64EncodedString(), mime: "audio/mp4"), to: chat)
                        } else { try await recorder.start() }
                    }
                }
                tool("location", "Share location") { confirmLocation = true }
                tool("chart.bar.xaxis", "Create poll") { creatingPoll = true }
                Spacer()
                Label("Encrypted", systemImage: "lock").font(.caption2).foregroundStyle(Palette.muted)
            }
        }.padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 2)
    }

    private func tool(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium))
                .frame(width: 36, height: 34)
        }.accessibilityLabel(label)
    }

    private func send(_ payload: Payload) {
        store.perform { try await store.send(payload, to: chat) }
    }
}

private struct ConversationDetails: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let chat: Conversation
    @State private var fingerprint: Member?

    var body: some View {
        NavigationStack {
            List {
                Section("Members") {
                    ForEach(chat.members.compactMap(store.member)) { member in
                        Button { fingerprint = member } label: {
                            HStack {
                                MemberAvatar(member: member, size: 33)
                                Text(member.name).foregroundStyle(Palette.ink)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }
                        }
                    }
                }
                Section("Privacy") {
                    Label("End-to-end encrypted", systemImage: "checkmark.shield")
                }
            }.navigationTitle("Conversation info")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                .sheet(item: $fingerprint) { member in
                    SafetyFingerprintScreen(member: member)
                }
        }
    }
}

private struct SafetyFingerprintScreen: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let member: Member
    @State private var entered = ""
    @State private var approving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Safety fingerprint") {
                    if let key = member.key {
                        Text(Privacy.fingerprint(key))
                            .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    } else {
                        Text("Invitation pending")
                    }
                }
                if store.needsFingerprintApproval(member) {
                    Section {
                        Text("Ask \(member.name) to open Conversation info on their own phone and tap their own name. Compare in person or over a trusted channel.")
                        TextField("Fingerprint from their phone", text: $entered, axis: .vertical)
                            .font(.system(.footnote, design: .monospaced))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button(approving ? "Verifying…" : "Verify and accept key") {
                            approving = true
                            error = nil
                            Task {
                                defer { approving = false }
                                do {
                                    try await store.approveFingerprint(member, entered: entered)
                                    dismiss()
                                } catch is CancellationError {
                                } catch { self.error = error.localizedDescription }
                            }
                        }.disabled(approving || entered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if let error { Text(error).foregroundStyle(.red) }
                    } header: { Text("Encryption key changed") }
                } else if member.id == store.user?.id {
                    Text("Show this fingerprint to the other person in person or over a trusted channel.")
                } else {
                    Text("Compare this fingerprint with the member through a trusted channel.")
                }
            }
            .navigationTitle(member.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(approving) }
        }
        .interactiveDismissDisabled(approving)
    }
}

private struct MessageRow: View {
    @EnvironmentObject private var store: ChatStore
    let row: OpenMessage
    let chat: Conversation
    let own: Bool
    let member: Member?
    let receipt: String
    @State private var save = false
    @State private var file: DataDocument?
    @State private var fileName = "attachment"

    var body: some View {
        HStack(alignment: .bottom, spacing: 7) {
            if own { Spacer(minLength: 29) }
            if !own { MemberAvatar(member: member, size: 27) }
            VStack(alignment: own ? .trailing : .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(own ? "You" : member?.name ?? "Member").font(.caption2.bold())
                    Text(row.message.date, style: .time).font(.caption2)
                }.foregroundStyle(Palette.muted)
                message
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .foregroundStyle(own ? .white : Palette.ink)
                    .background(own ? Palette.blue : .white, in: RoundedRectangle(cornerRadius: 13))
                    .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(own ? .clear : Palette.line) }
                if row.payload != nil { reactionChips }
                if own {
                    Label(receipt, systemImage: receipt == "Seen" ? "checkmark.circle.fill" : "checkmark")
                        .font(.caption2).foregroundStyle(receipt == "Seen" ? Palette.blue : Palette.muted)
                }
            }
            if !own { Spacer(minLength: 29) }
        }
        .fileExporter(isPresented: $save, document: file, contentType: .data, defaultFilename: fileName) { _ in file = nil }
    }

    @ViewBuilder private var reactionChips: some View {
        let reactions = store.interactionValues(row.id, kind: .reaction)
        let grouped = Dictionary(grouping: reactions) { $0.value ?? "" }
        if !grouped.isEmpty {
            HStack(spacing: 4) {
                ForEach(ChatReaction.allCases, id: \.self) { reaction in
                    if let people = grouped[reaction.rawValue], !people.isEmpty {
                        let mine = people.contains { $0.from == store.user?.id }
                        Button {
                            store.perform { try await store.react(reaction, to: row, in: chat) }
                        } label: {
                            Text("\(reaction.rawValue) \(people.count)")
                                .font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 4)
                                .background(mine ? Palette.blue.opacity(0.15) : .white, in: Capsule())
                                .overlay { Capsule().strokeBorder(mine ? Palette.blue : Palette.line) }
                        }
                        .buttonStyle(.plain)
                        .disabled(store.updatingInteraction(row.id, kind: .reaction))
                        .accessibilityLabel("\(reaction.title), \(people.count)")
                        .accessibilityAddTraits(mine ? .isSelected : [])
                    }
                }
            }
        }
    }

    @ViewBuilder private var message: some View {
        if let payload = row.payload {
            switch payload.type {
            case "text":
                Text(payload.value ?? "").font(.subheadline).textSelection(.enabled)
            case "poll":
                if let poll = payload.poll, poll.isValid {
                    ChatPollCard(chat: chat, row: row, question: payload.value ?? "Poll", poll: poll, own: own)
                }
            case "sticker":
                Text(payload.value ?? "").font(.largeTitle)
            case "gif":
                if let name = payload.value, ["hello", "spark", "party"].contains(name) {
                    AnimatedSticker(name: name).frame(width: 160, height: 93)
                        .clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityLabel("\(name) GIF")
                }
            case "voice":
                if let base64 = payload.data, let data = Data(base64Encoded: base64) { VoicePlayback(data: data, own: own) }
            case "file":
                Button {
                    guard let value = payload.data, let data = Data(base64Encoded: value) else { return }
                    fileName = URL(filePath: payload.name ?? "attachment").lastPathComponent
                    file = DataDocument(data: data)
                    save = true
                } label: {
                    Label(payload.name ?? "Attachment", systemImage: "doc.badge.arrow.down")
                        .font(.subheadline).foregroundStyle(own ? .white : Palette.blue)
                }
            case "call":
                VStack(alignment: .leading, spacing: 4) {
                    Label(payload.value ?? "Call", systemImage: payload.value == "Video call" ? "video.fill" : "phone.fill")
                        .font(.subheadline.weight(.semibold))
                    if let seconds = payload.duration, seconds > 0 {
                        Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))).font(.caption)
                    } else {
                        Text(payload.name ?? "Ended").font(.caption)
                    }
                }
            case "location":
                if let latitude = payload.lat, let longitude = payload.lon,
                   abs(latitude) <= 90, abs(longitude) <= 180,
                   let url = URL(string: "https://maps.apple.com/?ll=\(latitude),\(longitude)") {
                    Link(destination: url) {
                        Label("Open in Maps", systemImage: "location.fill")
                            .font(.subheadline).foregroundStyle(own ? .white : Palette.blue)
                    }
                }
            default:
                Text("Unsupported message").font(.subheadline)
            }
        } else { Text("This message could not be verified.").font(.subheadline) }
    }
}

private struct ChatPollCard: View {
    @EnvironmentObject private var store: ChatStore
    let chat: Conversation
    let row: OpenMessage
    let question: String
    let poll: ChatPoll
    let own: Bool

    var body: some View {
        let votes = store.interactionValues(row.id, kind: .vote).filter { vote in
            guard let value = vote.value, let index = Int(value) else { return false }
            return poll.choices.indices.contains(index) && chat.members.contains(vote.from)
        }
        let selected = votes.first { $0.from == store.user?.id }?.value
        VStack(alignment: .leading, spacing: 8) {
            Label(question, systemImage: "chart.bar.xaxis").font(.subheadline.bold())
            ForEach(poll.choices.indices, id: \.self) { index in
                let choice = poll.choices[index]
                let key = String(index)
                let count = votes.filter { $0.value == key }.count
                let mine = selected == key
                Button {
                    store.perform { try await store.vote(index, on: row, in: chat) }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: mine ? "checkmark.circle.fill" : "circle")
                        Text(choice).frame(maxWidth: .infinity, alignment: .leading)
                        Text(count, format: .number).monospacedDigit()
                    }
                    .font(.footnote).padding(8)
                    .background(own ? .white.opacity(0.15) : Palette.wash, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(store.updatingInteraction(row.id, kind: .vote))
                .accessibilityLabel("\(choice), \(count) votes")
                .accessibilityAddTraits(mine ? .isSelected : [])
            }
            Text(votes.count == 1 ? "1 vote" : "\(votes.count) votes").font(.caption)
        }.frame(minWidth: 182, maxWidth: 285, alignment: .leading)
    }
}

private struct NewChatPoll: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let chat: Conversation
    @State private var question = ""
    @State private var choices = [Choice(), Choice()]
    @State private var sending = false
    @State private var error: String?

    private struct Choice: Identifiable {
        let id = UUID()
        var text = ""
    }

    var body: some View {
        let title = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let poll = ChatPoll(choices: choices.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) })
        NavigationStack {
            Form {
                Section("Question") { TextField("What should we decide?", text: $question) }
                Section {
                    ForEach($choices) { $choice in
                        HStack {
                            TextField("Option", text: $choice.text)
                            if choices.count > 2 {
                                Button("Remove option", systemImage: "minus.circle", role: .destructive) {
                                    let id = choice.id
                                    choices.removeAll { $0.id == id }
                                }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                        }
                    }
                    if choices.count < 6 {
                        Button("Add option", systemImage: "plus") { choices.append(Choice()) }
                    }
                } header: { Text("Options") }
                  footer: { Text("Add 2–6 distinct options. Each person can cast one vote and change it later.") }
                if let error { Text(error).foregroundStyle(.red) }
            }.disabled(sending)
            .navigationTitle("New poll").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "Posting…" : "Post") {
                        sending = true
                        Task {
                            defer { sending = false }
                            do {
                                try await store.send(Payload(type: "poll", value: title, poll: poll),
                                                     to: chat, refreshHistory: false)
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }.disabled(sending || title.isEmpty || title.count > 160 || !poll.isValid)
                }
            }
        }.interactiveDismissDisabled(sending)
    }
}

struct ReactionList: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let target: String

    var body: some View {
        let rows = store.interactionValues(target, kind: .reaction)
        NavigationStack {
            List {
                if rows.isEmpty { Text("No reactions yet").foregroundStyle(Palette.muted) }
                ForEach(rows) { row in
                    if let value = row.value, let reaction = ChatReaction(rawValue: value) {
                        HStack {
                            MemberAvatar(member: store.member(row.from), size: 31)
                            Text(row.from == store.user?.id ? "You" : store.member(row.from)?.name ?? "Member")
                            Spacer()
                            Text(reaction.rawValue).accessibilityLabel(reaction.title)
                        }
                    }
                }
            }.navigationTitle("Reactions").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}

private struct ReceiptVisibility: ViewModifier {
    let changed: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollVisibilityChange(threshold: 0.25, changed)
                .onDisappear { changed(false) }
        } else {
            content.onAppear { changed(true) }.onDisappear { changed(false) }
        }
    }
}

struct DataDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct StickerPicker: View {
    @Environment(\.dismiss) private var dismiss
    let send: (Payload) -> Void
    let stickers = ["👋", "💙", "✨", "🎉", "🙌", "😂", "🫶", "☕"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    Text("Stickers").font(.headline)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 9) {
                        ForEach(stickers, id: \.self) { sticker in
                            Button { choose("sticker", sticker) } label: {
                                Text(sticker).font(.title2).frame(maxWidth: .infinity).padding(8)
                                    .background(Palette.wash, in: RoundedRectangle(cornerRadius: 9))
                            }
                        }
                    }
                    Text("GIFs").font(.headline)
                    ForEach(["hello", "spark", "party"], id: \.self) { name in
                        Button { choose("gif", name) } label: {
                            AnimatedSticker(name: name).frame(height: 79).clipShape(RoundedRectangle(cornerRadius: 9))
                        }.accessibilityLabel("Send \(name) GIF")
                    }
                }.padding(17)
            }.navigationTitle("Stickers and GIFs")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }.presentationDetents([.medium, .large])
    }

    private func choose(_ type: String, _ value: String) {
        send(Payload(type: type, value: value))
        dismiss()
    }
}

struct AnimatedSticker: UIViewRepresentable {
    let name: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        let tag = name + String(reduceMotion)
        guard view.accessibilityIdentifier != tag else { return }
        view.accessibilityIdentifier = tag
        guard let url = Bundle.main.url(forResource: name, withExtension: "gif"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
        let frames = (0..<CGImageSourceGetCount(source)).compactMap {
            CGImageSourceCreateImageAtIndex(source, $0, nil).map { UIImage(cgImage: $0) }
        }
        view.image = reduceMotion ? frames.first : UIImage.animatedImage(with: frames, duration: 1.56)
    }
}

@MainActor
final class VoiceRecorder: ObservableObject {
    @Published private(set) var recording = false
    private var recorder: AVAudioRecorder?
    private var file: URL?

    func start() async throws {
        guard !recording else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            throw AppError("Allow microphone access in Settings to record a voice message.")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000
        ])
        guard recorder.record(forDuration: 120) else {
            try? session.setActive(false)
            throw AppError("Could not start voice recording.")
        }
        self.recorder = recorder
        file = url
        recording = true
    }

    func stop() throws -> Data {
        guard let file else { throw AppError("No recording is available.") }
        recorder?.stop()
        defer { cancel() }
        return try Data(contentsOf: file)
    }

    func cancel() {
        guard recording else { return }
        recorder?.stop()
        recorder = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        recording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

struct VoicePlayback: View {
    @EnvironmentObject private var store: ChatStore
    let data: Data
    let own: Bool
    @State private var player: AVAudioPlayer?
    @State private var playing = false

    var body: some View {
        Button {
            if player?.isPlaying == true { player?.pause(); playing = false; return }
            guard store.calls.active == nil, !store.calls.connecting else {
                store.error = "Voice playback is unavailable during a call."
                return
            }
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            if player == nil { player = try? AVAudioPlayer(data: data) }
            guard let player else { return }
            playing = player.play()
            Task { @MainActor in
                while player.isPlaying { try? await Task.sleep(for: .milliseconds(200)) }
                playing = false
            }
        } label: {
            Label("Voice message", systemImage: playing ? "pause.circle.fill" : "play.circle.fill")
                .foregroundStyle(own ? .white : Palette.blue).font(.subheadline)
        }.onDisappear { player?.stop() }
    }
}

@MainActor
final class SingleLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var pending: CheckedContinuation<CLLocationCoordinate2D, Error>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func fetch() async throws -> CLLocationCoordinate2D {
        guard pending == nil else { throw AppError("A location request is already running.") }
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
            default: finish(.failure(AppError("Location permission is unavailable.")))
            }
        }
    }

    private func finish(_ result: Result<CLLocationCoordinate2D, Error>) {
        let request = pending
        pending = nil
        request?.resume(with: result)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard self.pending != nil else { return }
            switch manager.authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
            case .denied, .restricted: self.finish(.failure(AppError("Location permission was denied.")))
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            if let coordinate = locations.last?.coordinate { self.finish(.success(coordinate)) }
            else { self.finish(.failure(AppError("Location could not be found."))) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(.failure(error)) }
    }
}
