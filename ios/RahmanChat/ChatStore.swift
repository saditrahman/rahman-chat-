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

    let calls = CallController()
    private var connection: API?
    private var identity: PrivateIdentity?
    private var poll: Task<Void, Never>?
    private var generation = UUID()
    private var foreground = true

    init() {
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
        startPolling()
    }

    func logout() async throws {
        await calls.finish()
        defer { forget() }
        _ = try await api().request("/logout", method: "POST")
    }

    private func forget() {
        poll?.cancel()
        generation = UUID()
        calls.reset()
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
        if phase == .active { foreground = true; calls.setBackgrounded(false) }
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
        if chats != rooms { chats = rooms }
        if stories.map(\.id) != latestStories.map(\.id) { stories = latestStories }
        if let id = user?.id { user = member(id) }
        for signal in incoming where version == generation {
            guard let chat = rooms.first(where: { $0.id == signal.chat }) else { continue }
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
        for room in rooms where room.id != selected?.id && (previews[room.id]?.message.time ?? 0) < room.updated {
            let rows: [Message] = try await api.get("/chats/\(room.id)/messages?latest=1")
            guard version == generation else { return }
            if let row = rows.first { previews[room.id] = decode(row, chatID: room.id) }
        }
    }

    func create(_ ids: [String], name: String = "") async throws {
        let data = try await api().send("/chats", ConversationRequest(members: ids, name: name))
        let chat = try JSONDecoder().decode(Conversation.self, from: data)
        if !chats.contains(where: { $0.id == chat.id }) { chats.insert(chat, at: 0) }
        selected = chat
        try await load(chat)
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
        let new = rows.filter { !known.contains($0.id) }.map { decode($0, chatID: chat.id) }
        guard !new.isEmpty else { return }
        let merged = (existing + new).sorted {
            ($0.message.time, $0.id) < ($1.message.time, $1.id)
        }
        histories[chat.id] = merged
        previews[chat.id] = merged.last
    }

    func send(_ payload: Payload, to chat: Conversation) async throws {
        let box = try seal(payload, to: chat.members, label: "chat:" + chat.id)
        _ = try await api().send("/chats/\(chat.id)/messages", MessageRequest(box: box))
        try await load(chat)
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

    private func verify(_ member: Member) throws {
        guard let key = member.key, let owner = user?.id, let origin = connection?.address else {
            throw AppError("\(member.name) needs to activate their invitation first.")
        }
        let slot = "fingerprint:\(origin.absoluteString):\(owner):\(member.id)"
        let value = Privacy.fingerprint(key)
        if let pinned = UserDefaults.standard.string(forKey: slot), pinned != value {
            throw AppError("\(member.name)’s encryption key changed. Compare safety fingerprints.")
        }
        UserDefaults.standard.set(value, forKey: slot)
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
