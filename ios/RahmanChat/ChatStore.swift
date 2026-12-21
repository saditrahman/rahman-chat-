import Foundation
import SwiftUI

private final class SameOriginSession: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct HTTPFailure: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

private struct API {
    let address: URL
    var token: String? = nil
    private static let network: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 16
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: SameOriginSession(), delegateQueue: nil)
    }()

    init(_ address: String, token: String? = nil) throws {
        guard var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.path.isEmpty || parts.path == "/", parts.query == nil, parts.fragment == nil else {
            throw AppError("Enter the server origin, such as https://chat.example.com.")
        }
        parts.path = ""
        parts.scheme = parts.scheme?.lowercased()
        parts.host = host.lowercased()
        if parts.scheme == "https", parts.port == 443 { parts.port = nil }
        if parts.scheme == "http", parts.port == 80 { parts.port = nil }
        if parts.scheme != "https" {
            #if DEBUG
            guard parts.scheme == "http", host.lowercased() == "localhost" else {
                throw AppError("The server must use HTTPS. Debug builds also accept http://localhost.")
            }
            #else
            throw AppError("The server must use HTTPS.")
            #endif
        }
        guard let url = parts.url else { throw AppError("Invalid server address.") }
        self.address = url
        self.token = token
    }

    func get<T: Decodable>(_ path: String, timeout: TimeInterval = 16) async throws -> T {
        try JSONDecoder().decode(T.self, from: await request(path, timeout: timeout))
    }

    func send<T: Encodable>(_ path: String, _ data: T, method: String = "POST") async throws -> Data {
        try await request(path, method: method, body: JSONEncoder().encode(data))
    }

    func request(_ path: String, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 16) async throws -> Data {
        guard let url = URL(string: "/api" + path, relativeTo: address) else { throw AppError("Invalid request.") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(address.absoluteString, forHTTPHeaderField: "Origin")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await Self.network.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let reason = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw HTTPFailure(status: status, message: reason ?? "Request failed (\(status)).")
        }
        return data
    }
}

private struct ReceiptVisibilityResult: Decodable {
    let receipts: [String: [String: Int]]
    let removed: [String]
    let through: Int64
}

@MainActor
final class ChatStore: ObservableObject {
    @Published private(set) var user: Member?
    @Published private(set) var users: [Member] = []
    @Published private(set) var chats: [Conversation] = []
    @Published private(set) var stories: [Story] = []
    @Published private(set) var histories: [String: [OpenMessage]] = [:]
    @Published private(set) var previews: [String: OpenMessage] = [:]
    @Published private(set) var busy = false
    @Published var selected: Conversation?
    @Published var error: String?
    private let server: String = {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["RAHMAN_CHAT_SERVER_URL"], !override.isEmpty {
            return override
        }
        #endif
        return "https://rahman-chat-api.onrender.com"
    }()

    @Published private var interactions: [String: [String: ChatInteraction]] = [:]
    @Published private var updatingInteractions: Set<String> = []
    @Published private(set) var receiptStatus: [String: String] = [:]
    @Published private(set) var family: [String: FamilyPosition] = [:]
    let journeys = JourneyTracker()
    private var pendingDelivery: [String: Set<String>] = [:]
    private var pendingSeen: [String: Set<String>] = [:]
    private var visibleMessages: [String: Set<String>] = [:]
    private var acknowledgedSeen: Set<String> = []
    private var clearedThrough: [String: Int64] = [:]
    private var removedMessages: Set<String> = []
    private var mapUsers = 0
    private var nextFamilyRefresh = Date.distantPast

    let calls = CallController()
    private var connection: API?
    private var identity: PrivateIdentity?
    private var poll: Task<Void, Never>?
    private var generation = UUID()
    private var foreground = true

    init() {
        journeys.publish = { [weak self] position in
            guard let self, self.user != nil else { return }
            try await self.sendFamilyPosition(position)
        }
        journeys.onError = { [weak self] message in self?.error = message }
        calls.send = { [weak self] call, recipient, type, payload in
            try await self?.sendSignal(call, to: recipient, type: type, payload: payload)
        }
        calls.displayName = { [weak self] id in self?.member(id)?.name ?? "Member" }
        calls.ice = { [weak self] in
            guard let self else { return [] }
            do {
                return try await self.api().get("/ice", timeout: 75)
            } catch let error as URLError where error.code == .timedOut {
                throw AppError("The call server took too long to respond. Wait a moment and try again.")
            } catch let error as HTTPFailure where error.status == 401 {
                throw AppError("Your sign-in has expired. Sign in again to place a call.")
            }
        }
        calls.log = { [weak self] chat, payload in
            guard let self else { return }
            try await self.send(payload, to: chat)
        }
        calls.onError = { [weak self] error in self?.error = error.localizedDescription }
    }

    func perform(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await work() }
            catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }

    private func api() throws -> API {
        guard let connection else { throw AppError("Sign in to continue.") }
        return connection
    }

    func restore() async {
        guard user == nil, !busy, let stored = DeviceVault.load() else { return }
        busy = true
        defer { busy = false }
        do {
            let connection = try API(server, token: stored.token)
            guard connection.address.absoluteString == stored.address else { return }
            let session: Session = try await connection.get("/me")
            guard session.user.id == stored.id else { throw AppError("The saved session changed.") }
            try activate(session.user, token: stored.token, api: connection, identity: stored.identity)
        } catch let failure as HTTPFailure where failure.status == 401 {
            DeviceVault.clear()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func login(email: String, password: String, invitation: String) async throws {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let code = invitation.trimmingCharacters(in: .whitespacesAndNewlines)
        let service = try API(server)
        guard !email.isEmpty, !password.isEmpty else { throw AppError("Enter your email and password.") }
        guard code.isEmpty || password.count >= 12 else { throw AppError("Use a password of at least 12 characters.") }
        let prepared = try await Task.detached {
            let input = try Privacy.auth(email, password: password)
            if code.isEmpty {
                return (Credentials(email: email, auth: input, invite: nil, key: nil, vault: nil), nil as PrivateIdentity?)
            }
            let new = PrivateIdentity()
            let vault = try Privacy.wrap(new, email: email, password: password)
            return (Credentials(email: email, auth: input, invite: code, key: try new.publicKeys(), vault: vault), new)
        }.value
        let result = try await service.send("/login", prepared.0)
        let session = try JSONDecoder().decode(Session.self, from: result)
        let local: PrivateIdentity
        if let created = prepared.1, session.vault == prepared.0.vault {
            local = created
        } else {
            local = try await Task.detached { try Privacy.unwrap(session.vault, email: email, password: password) }.value
        }
        guard let token = session.token else { throw AppError("The server returned no session token.") }
        try activate(session.user, token: token, api: service, identity: local)
    }

    private func activate(_ member: Member, token: String, api: API, identity: PrivateIdentity) throws {
        guard try identity.publicKeys() == member.key else { throw AppError("The account’s encryption keys do not match.") }
        try DeviceVault.save(StoredSession(address: api.address.absoluteString, id: member.id, token: token, identity: identity))
        connection = api
        connection?.token = token
        self.identity = identity
        user = member
        journeys.setOwner(member.id, key: member.key?.exchange)
        startPolling()
    }

    func logout() async throws {
        await calls.finish()
        await journeys.stopSharingForLogout()
        defer { forget() }
        _ = try await api().request("/logout", method: "POST")
    }

    private func forget() {
        poll?.cancel()
        generation = UUID()
        calls.reset()
        journeys.setOwner(nil, key: nil)
        interactions = [:]
        updatingInteractions = []
        receiptStatus = [:]
        family = [:]
        pendingDelivery = [:]
        pendingSeen = [:]
        visibleMessages = [:]
        acknowledgedSeen = []
        clearedThrough = [:]
        removedMessages = []
        DeviceVault.clear()
        user = nil
        connection = nil
        identity = nil
        chats = []
        stories = []
        users = []
        histories = [:]
        previews = [:]
        selected = nil
    }

    func member(_ id: String) -> Member? {
        users.first { $0.id == id } ?? (user?.id == id ? user : nil)
    }

    func title(_ chat: Conversation) -> String {
        if !chat.name.isEmpty { return chat.name }
        return chat.members.first { $0 != user?.id }.flatMap(member)?.name ?? "Private chat"
    }

    func peer(_ chat: Conversation) -> Member? {
        chat.name.isEmpty ? chat.members.first { $0 != user?.id }.flatMap(member) : nil
    }

    private func startPolling() {
        poll?.cancel()
        generation = UUID()
        let version = generation
        poll = Task { [weak self] in
            while !Task.isCancelled, let self {
                do { try await self.refresh(version) }
                catch let failure as HTTPFailure where failure.status == 401 {
                    if version == self.generation { self.forget() }
                    return
                } catch {}
                try? await Task.sleep(for: .milliseconds(1450))
            }
        }
    }

    func setScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            foreground = true
            calls.setBackgrounded(false)
            for (chatID, ids) in visibleMessages {
                pendingSeen[chatID, default: []].formUnion(ids.subtracting(acknowledgedSeen))
            }
        }
        if phase == .background { foreground = false; calls.setBackgrounded(true) }
    }

    private func refresh(_ version: UUID) async throws {
        let api = try api()
        async let directory: [Member] = api.get(foreground ? "/directory?active=1" : "/directory")
        async let conversations: [Conversation] = api.get("/chats")
        async let cards: [Story] = api.get("/stories")
        async let signals: [Signal] = api.get("/signals")
        let (members, rooms, latestStories, incoming) = try await (directory, conversations, cards, signals)
        guard version == generation else { return }
        if users != members { users = members }
        let visibleRooms = rooms.filter { $0.updated > (clearedThrough[$0.id] ?? 0) }
        if chats != visibleRooms { chats = visibleRooms }
        if stories.map(\.id) != latestStories.map(\.id) { stories = latestStories }
        if let id = user?.id { user = member(id) }
        for signal in incoming where version == generation {
            var room = rooms.first(where: { $0.id == signal.chat })
            if room == nil { room = try? await api.get("/chats/\(signal.chat)") }
            guard let chat = room, version == generation else { continue }
            do {
                let data: SignalData = try unseal(signal.data, from: signal.from, label: signalLabel(
                    chat.id, signal.call, signal.from, signal.to, signal.type
                ))
                await calls.receive(signal, data: data, chat: chat, title: title(chat), selfID: user?.id ?? "")
            } catch {
                self.error = error.localizedDescription
            }
            _ = try await api.send("/signals/ack", ["id": signal.id])
        }
        if let selected, version == generation { try await load(selected) }
        for room in visibleRooms where room.id != selected?.id && (previews[room.id]?.message.time ?? 0) < room.updated {
            let rows: [Message] = try await api.get("/chats/\(room.id)/messages?latest=1")
            guard version == generation else { return }
            if let row = rows.first, isVisible(row, chatID: room.id) {
                let message = decode(row, chatID: room.id)
                previews[room.id] = message
                enqueueDelivery([message], chatID: room.id)
            }
        }
        await syncReceipts(version)
        if (mapUsers > 0 || foreground), Date() >= nextFamilyRefresh {
            nextFamilyRefresh = Date().addingTimeInterval(mapUsers > 0 || family.values.contains(where: \.driving) ? 4 : 6)
            try? await refreshFamily()
        }
    }

    func create(_ ids: [String], name: String = "") async throws {
        let chat = try await findOrCreateConversation(ids, name: name)
        if chat.updated > (clearedThrough[chat.id] ?? 0), !chats.contains(where: { $0.id == chat.id }) {
            chats.insert(chat, at: 0)
        }
        selected = chat
        try await load(chat)
    }

    func findOrCreateConversation(_ ids: [String], name: String = "") async throws -> Conversation {
        let version = generation
        let data = try await api().send("/chats", ConversationRequest(members: ids, name: name))
        guard version == generation else { throw CancellationError() }
        return try JSONDecoder().decode(Conversation.self, from: data)
    }

    func load(_ chat: Conversation, earlier: Bool = false) async throws {
        let version = generation
        let current = histories[chat.id] ?? []
        let edge = earlier ? current.first?.message : current.last?.message
        let cursor = edge.map { "?\(earlier ? "before" : "after")=\($0.time)&cursor=\($0.id)" } ?? ""
        let rows: [Message] = try await api().get("/chats/\(chat.id)/messages" + cursor)
        guard version == generation, !rows.isEmpty else { return }
        let existing = histories[chat.id] ?? []
        let known = Set(existing.map(\.id))
        let new = rows.filter { !known.contains($0.id) && isVisible($0, chatID: chat.id) }.map { decode($0, chatID: chat.id) }
        guard !new.isEmpty else { return }
        let merged = (existing + new).sorted {
            ($0.message.time, $0.id) < ($1.message.time, $1.id)
        }
        histories[chat.id] = merged
        enqueueDelivery(new, chatID: chat.id)
        previews[chat.id] = merged.last
    }

    private func isVisible(_ message: Message, chatID: String) -> Bool {
        message.time > (clearedThrough[chatID] ?? 0) && !removedMessages.contains(message.id)
    }

    private func applyRemoval(_ removed: [String], through: Int64, chatID: String) {
        clearedThrough[chatID] = max(through, clearedThrough[chatID] ?? 0)
        removedMessages.formUnion(removed)
        if let rows = histories[chatID] {
            let remaining = rows.filter { isVisible($0.message, chatID: chatID) }
            if remaining.count != rows.count { histories[chatID] = remaining }
        }
        if let preview = previews[chatID], !isVisible(preview.message, chatID: chatID) {
            previews.removeValue(forKey: chatID)
        }
        if chats.contains(where: { $0.id == chatID && $0.updated <= through }) {
            chats.removeAll { $0.id == chatID && $0.updated <= through }
        }
        for id in removed { receiptStatus.removeValue(forKey: id) }
    }

    func deleteMessage(_ row: OpenMessage, in chat: Conversation, forEveryone: Bool) async throws {
        let version = generation
        let scope = forEveryone ? "everyone" : "me"
        _ = try await api().request("/chats/\(chat.id)/messages/\(row.id)?scope=\(scope)", method: "DELETE")
        guard version == generation else { return }
        applyRemoval([row.id], through: 0, chatID: chat.id)
    }

    func deleteChat(_ chat: Conversation) async throws {
        let version = generation
        let data = try await api().request("/chats/\(chat.id)/history", method: "DELETE")
        let result = try JSONDecoder().decode([String: Int64].self, from: data)
        guard version == generation, let through = result["through"] else { return }
        applyRemoval([], through: through, chatID: chat.id)
    }

    func interactionValues(_ target: String, kind: InteractionKind) -> [ChatInteraction] {
        (interactions[target]?.values.filter { $0.kind == kind && $0.value != nil } ?? [])
            .sorted { $0.from < $1.from }
    }

    func updatingInteraction(_ target: String, kind: InteractionKind) -> Bool {
        updatingInteractions.contains(target + ":" + kind.rawValue)
    }

    func react(_ reaction: ChatReaction, to row: OpenMessage, in chat: Conversation) async throws {
        let previous = interactionValues(row.id, kind: .reaction).first { $0.from == user?.id }?.value
        try await updateInteraction(target: row.id, kind: .reaction,
                                    value: previous == reaction.rawValue ? nil : reaction.rawValue,
                                    scope: chat.id, recipients: chat.members,
                                    path: "/chats/\(chat.id)/interactions/\(row.id)/reaction")
    }

    func vote(_ choice: Int, on row: OpenMessage, in chat: Conversation) async throws {
        guard row.payload?.poll?.choices.indices.contains(choice) == true else { return }
        let previous = interactionValues(row.id, kind: .vote).first { $0.from == user?.id }?.value
        let selected = String(choice)
        try await updateInteraction(target: row.id, kind: .vote, value: previous == selected ? nil : selected,
                                    scope: chat.id, recipients: chat.members,
                                    path: "/chats/\(chat.id)/interactions/\(row.id)/vote")
    }

    func react(_ reaction: ChatReaction, to story: Story) async throws {
        guard let owner = user?.id, owner != story.from else { return }
        let previous = interactionValues(story.id, kind: .reaction).first { $0.from == owner }?.value
        try await updateInteraction(target: story.id, kind: .reaction,
                                    value: previous == reaction.rawValue ? nil : reaction.rawValue,
                                    scope: "story", recipients: [owner, story.from],
                                    path: "/stories/\(story.id)/reactions")
    }

    func refreshStoryReactions(_ story: Story) async throws {
        let version = generation
        let rows: [InteractionEnvelope] = try await api().get("/stories/\(story.id)/reactions")
        guard version == generation, !Task.isCancelled else { return }
        applyInteractions(rows, scope: "story")
    }

    func refreshChatInteractions(_ chat: Conversation) async {
        let version = generation
        let ids = (histories[chat.id] ?? []).filter { $0.payload != nil }.map(\.id)
        guard let api = try? api() else { return }
        for start in stride(from: 0, to: ids.count, by: 40) {
            guard version == generation, !Task.isCancelled, selected?.id == chat.id else { return }
            let targets = Array(ids[start..<min(start + 40, ids.count)])
            guard let data = try? await api.send("/chats/\(chat.id)/interactions/query", ["targets": targets]),
                  let rows = try? JSONDecoder().decode([InteractionEnvelope].self, from: data),
                  version == generation, !Task.isCancelled else { return }
            applyInteractions(rows, scope: chat.id)
        }
    }

    private func updateInteraction(target: String, kind: InteractionKind, value: String?, scope: String,
                                   recipients: [String], path: String) async throws {
        let key = target + ":" + kind.rawValue
        guard let owner = user?.id, updatingInteractions.insert(key).inserted else { return }
        let version = generation
        defer { if version == generation { updatingInteractions.remove(key) } }
        let box = try seal(InteractionValue(value: value), to: recipients,
                           label: interactionLabel(scope, target, kind, owner))
        let data = try await api().send(path, MessageRequest(box: box), method: "PUT")
        let row = try JSONDecoder().decode(InteractionEnvelope.self, from: data)
        guard version == generation else { return }
        applyInteractions([row], scope: scope)
    }

    private func applyInteractions(_ rows: [InteractionEnvelope], scope: String) {
        var updated = interactions
        var changed = false
        for row in rows where row.revision > (updated[row.target]?[row._id]?.revision ?? 0) {
            guard let clear: InteractionValue = try? unseal(row.box, from: row.from,
                label: interactionLabel(scope, row.target, row.kind, row.from)) else { continue }
            updated[row.target, default: [:]][row._id] = ChatInteraction(
                id: row._id, from: row.from, kind: row.kind, value: clear.value, revision: row.revision
            )
            changed = true
        }
        if changed { interactions = updated }
    }

    private func interactionLabel(_ scope: String, _ target: String, _ kind: InteractionKind, _ owner: String) -> String {
        ["interaction", scope, target, kind.rawValue, owner].joined(separator: ":")
    }

    func send(_ payload: Payload, to chat: Conversation, refreshHistory: Bool = true) async throws {
        let box = try seal(payload, to: chat.members, label: "chat:" + chat.id)
        _ = try await api().send("/chats/\(chat.id)/messages", MessageRequest(box: box))
        if refreshHistory { try await load(chat) }
    }

    private func enqueueDelivery(_ rows: [OpenMessage], chatID: String) {
        let received = rows.filter { $0.message.from != user?.id && $0.payload != nil }
        pendingDelivery[chatID, default: []].formUnion(received.map(\.id))
    }

    func messageVisibility(_ row: OpenMessage, chatID: String, visible: Bool) {
        guard row.message.from != user?.id, row.payload != nil else { return }
        if visible {
            visibleMessages[chatID, default: []].insert(row.id)
            if foreground && !acknowledgedSeen.contains(row.id) {
                pendingSeen[chatID, default: []].insert(row.id)
            }
        } else {
            visibleMessages[chatID]?.remove(row.id)
        }
    }

    private func syncReceipts(_ version: UUID) async {
        guard let api = try? api(), let owner = user?.id else { return }
        let active = selected
        let ids = Set(pendingDelivery.keys).union(pendingSeen.keys)
            .union(active.map { [$0.id] } ?? []).union(previews.keys)
        for chatID in ids {
            guard version == generation else { return }
            let delivered = Array((pendingDelivery[chatID] ?? []).prefix(100))
            let seen = Array((pendingSeen[chatID] ?? []).prefix(100))
            let check = Array((active?.id == chatID ? histories[chatID] ?? [] : [])
                .filter { $0.message.from == owner }.suffix(100).map(\.id))
            let tracked = active?.id == chatID ? (histories[chatID] ?? []).map(\.id)
                : previews[chatID].map { [$0.id] } ?? []
            let visibility = Array(tracked.suffix(100))
            guard !delivered.isEmpty || !seen.isEmpty || !check.isEmpty || !visibility.isEmpty else { continue }
            guard let data = try? await api.send("/chats/\(chatID)/receipts", [
                "delivered": delivered, "seen": seen, "check": check, "visibility": visibility
            ]), let result = try? JSONDecoder().decode(ReceiptVisibilityResult.self, from: data),
                version == generation else { continue }
            applyRemoval(result.removed, through: result.through, chatID: chatID)
            let older = Array(tracked.dropLast(visibility.count))
            for start in stride(from: 0, to: older.count, by: 100) {
                let batch = Array(older[start..<min(start + 100, older.count)])
                guard let data = try? await api.send("/chats/\(chatID)/receipts", ["visibility": batch]),
                      let extra = try? JSONDecoder().decode(ReceiptVisibilityResult.self, from: data),
                      version == generation else { break }
                applyRemoval(extra.removed, through: extra.through, chatID: chatID)
            }
            guard version == generation else { return }
            pendingDelivery[chatID]?.subtract(delivered)
            pendingSeen[chatID]?.subtract(seen)
            acknowledgedSeen.formUnion(seen)
            if pendingDelivery[chatID]?.isEmpty == true { pendingDelivery.removeValue(forKey: chatID) }
            if pendingSeen[chatID]?.isEmpty == true { pendingSeen.removeValue(forKey: chatID) }
            let peers = (active?.members ?? []).filter { $0 != owner }
            for id in check where !peers.isEmpty && !removedMessages.contains(id) {
                let levels = peers.map { result.receipts[id]?[$0] ?? 0 }
                let status = levels.allSatisfy { $0 >= 2 } ? "Seen"
                    : levels.allSatisfy { $0 >= 1 } ? "Delivered" : "Sent"
                if receiptStatus[id] != status { receiptStatus[id] = status }
            }
        }
    }

    func setFamilyMapVisible(_ visible: Bool) {
        mapUsers = max(0, mapUsers + (visible ? 1 : -1))
        if visible { nextFamilyRefresh = .distantPast }
    }

    func refreshFamily() async throws {
        let version = generation
        let fresh = family.filter { Date().timeIntervalSince($0.value.updated) < 90 }
        if fresh != family { family = fresh }
        let rows: [FamilyEnvelope] = try await api().get("/family/live")
        guard version == generation else { return }
        var positions: [String: FamilyPosition] = [:]
        for row in rows {
            let position: FamilyPosition? = try? unseal(row.box, from: row._id, label: "live:" + row._id)
            positions[row._id] = position
        }
        family = positions
    }

    private func sendFamilyPosition(_ position: FamilyPosition?) async throws {
        let api = try api()
        guard let position else {
            _ = try await api.request("/family/live", method: "DELETE")
            return
        }
        guard let user else { return }
        let recipients = users.filter { $0.key != nil && $0.id != user.id }.map(\.id) + [user.id]
        let box = try seal(position, to: recipients, label: "live:" + user.id)
        _ = try await api.send("/family/live", MessageRequest(box: box), method: "PUT")
    }

    func driveHistory() async throws -> [DriveRecord] {
        guard let owner = user?.id else { return [] }
        let api = try api()
        var results: [DriveRecord] = []
        var next = ""
        while !Task.isCancelled {
            let page: [FamilyEnvelope] = try await api.get("/drives" + next)
            for row in page {
                if let record: DriveRecord = try? unseal(row.box, from: owner, label: "drive:" + row._id) {
                    results.append(record)
                }
            }
            guard page.count == 20, let after = page.last?._id else { break }
            next = "?after=" + after
        }
        return results.sorted { $0.started > $1.started }
    }

    func saveDrive(_ drive: DriveRecord) async throws {
        guard let owner = user?.id else { throw AppError("Sign in before saving a drive.") }
        let box = try seal(drive, to: [owner], label: "drive:" + drive.id)
        _ = try await api().send("/drives/" + drive.id, MessageRequest(box: box), method: "PUT")
    }

    func deleteDrive(_ drive: DriveRecord) async throws {
        _ = try await api().request("/drives/" + drive.id, method: "DELETE")
    }

    func share(_ payload: Payload) async throws {
        let api = try api()
        let directory: [Member] = try await api.get("/directory")
        users = directory
        let nonce = UUID().uuidString
        let box = try seal(payload, to: directory.filter { $0.key != nil }.map(\.id), label: "story:" + nonce)
        _ = try await api.send("/stories", MessageRequest(box: box, nonce: nonce))
        stories = try await api.get("/stories")
    }

    func read(_ story: Story) throws -> Payload {
        try unseal(story.box, from: story.from, label: "story:" + story.nonce)
    }

    func delete(_ story: Story) async throws {
        _ = try await api().request("/stories/" + story.id, method: "DELETE")
        stories.removeAll { $0.id == story.id }
    }

    func update(_ profile: ProfileChange) async throws {
        let api = try api()
        _ = try await api.send("/profile", profile, method: "PATCH")
        let result: Session = try await api.get("/me")
        user = result.user
        users = users.map { $0.id == result.user.id ? result.user : $0 }
    }

    func changePassword(from current: String, to new: String) async throws {
        guard new.count >= 12 else { throw AppError("Use a password of at least 12 characters.") }
        let api = try api()
        let session: Session = try await api.get("/me")
        let email = session.user.id
        let change = try await Task.detached {
            let identity = try Privacy.unwrap(session.vault, email: email, password: current)
            let input = try PasswordChange(current: Privacy.auth(email, password: current),
                                           auth: Privacy.auth(email, password: new),
                                           vault: Privacy.wrap(identity, email: email, password: new))
            return (input, identity)
        }.value
        poll?.cancel()
        generation = UUID()
        do {
            let data = try await api.send("/password", change.0)
            let result = try JSONDecoder().decode(Session.self, from: data)
            guard let token = result.token else { throw AppError("The server returned no session token.") }
            try activate(result.user, token: token, api: api, identity: change.1)
        } catch {
            startPolling()
            throw error
        }
    }

    func call(_ chat: Conversation, video: Bool) async throws {
        guard let selfID = user?.id else { return }
        for id in chat.members {
            guard let member = member(id) else { throw AppError("Member unavailable.") }
            try verify(member)
        }
        try await calls.start(chat: chat, title: title(chat), selfID: selfID, video: video)
    }

    private func decode(_ row: Message, chatID: String) -> OpenMessage {
        let payload: Payload? = try? unseal(row.box, from: row.from, label: "chat:" + chatID)
        return OpenMessage(message: row, payload: payload)
    }

    func needsFingerprintApproval(_ member: Member) -> Bool {
        guard member.id != user?.id, let key = member.key, let slot = fingerprintSlot(for: member.id),
              let pinned = UserDefaults.standard.string(forKey: slot) else { return false }
        return pinned != Privacy.fingerprint(key)
    }

    func approveFingerprint(_ displayed: Member, entered: String) async throws {
        guard let key = displayed.key, needsFingerprintApproval(displayed),
              let slot = fingerprintSlot(for: displayed.id) else {
            throw AppError("This fingerprint can’t be approved. Reopen the member’s details.")
        }
        let expected = Privacy.fingerprint(key)
        guard entered.filter({ !$0.isWhitespace }).uppercased() == expected.filter({ !$0.isWhitespace }).uppercased() else {
            throw AppError("The fingerprints don’t match. Check the one shown on the member’s phone.")
        }
        let version = generation
        let directory: [Member] = try await api().get("/directory")
        guard version == generation else { throw CancellationError() }
        guard directory.first(where: { $0.id == displayed.id })?.key == key else {
            throw AppError("The key changed again. Reopen the member’s details and compare the new fingerprint.")
        }
        users = directory
        UserDefaults.standard.set(expected, forKey: slot)
        for (chatID, rows) in histories {
            if rows.contains(where: { $0.message.from == displayed.id && $0.payload == nil }) {
                histories[chatID] = rows.map { row in
                    row.message.from == displayed.id && row.payload == nil ? decode(row.message, chatID: chatID) : row
                }
            }
        }
        for (chatID, row) in previews where row.message.from == displayed.id && row.payload == nil {
            previews[chatID] = decode(row.message, chatID: chatID)
        }
    }

    private func fingerprintSlot(for memberID: String) -> String? {
        guard let owner = user?.id, let origin = connection?.address else { return nil }
        return "fingerprint:\(origin.absoluteString):\(owner):\(memberID)"
    }

    private func verify(_ member: Member) throws {
        guard let key = member.key, let slot = fingerprintSlot(for: member.id) else {
            throw AppError("\(member.name) needs to activate their invitation first.")
        }
        if member.id == user?.id {
            guard try identity?.publicKeys() == key else { throw AppError("Your account’s encryption key does not match this device.") }
            return
        }
        if needsFingerprintApproval(member) {
            throw AppError("\(member.name)’s encryption key changed. Open Conversation info to compare fingerprints.")
        }
        UserDefaults.standard.set(Privacy.fingerprint(key), forKey: slot)
    }

    private func seal<T: Encodable>(_ value: T, to ids: [String], label: String) throws -> Envelope {
        guard let identity else { throw AppError("Sign in to continue.") }
        let recipients = try ids.map { id in
            guard let member = member(id) else { throw AppError("Member unavailable.") }
            try verify(member)
            return member
        }
        return try Privacy.seal(value, for: recipients, label: label, identity: identity)
    }

    private func unseal<T: Decodable>(_ box: Envelope, from sender: String, label: String) throws -> T {
        guard let identity, let owner = user?.id, let member = member(sender) else {
            throw AppError("Missing encryption key.")
        }
        try verify(member)
        return try Privacy.open(box, sender: member, label: label, owner: owner, identity: identity)
    }

    private func signalLabel(_ chat: String, _ call: String, _ from: String, _ to: String, _ type: String) -> String {
        ["rtc", chat, call, from, to, type].joined(separator: "\u{1F}")
    }

    private func sendSignal(_ call: CallRoom, to id: String, type: String, payload: SignalData) async throws {
        let box = try seal(payload, to: [id], label: signalLabel(call.chat.id, call.id, call.selfID, id, type))
        _ = try await api().send("/chats/\(call.chat.id)/signal", SignalRequest(to: id, call: call.id, type: type, data: box))
    }
}
