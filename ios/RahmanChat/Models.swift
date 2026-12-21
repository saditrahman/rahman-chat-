import Foundation

struct PublicIdentity: Codable, Equatable {
    let exchange: String
    let signing: String
}

struct Member: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let avatar: String
    let bio: String
    let key: PublicIdentity?
    var online: Bool? = nil

    var initials: String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
}

struct Conversation: Codable, Identifiable, Hashable {
    let _id: String
    let name: String
    let members: [String]
    let updated: Int64
    var id: String { _id }
}

struct Envelope: Codable {
    let ephemeral: String
    let iv: String
    let data: String
    let keys: [String: String]
    let sig: String
}

struct Payload: Codable {
    let type: String
    var value: String? = nil
    var name: String? = nil
    var data: String? = nil
    var mime: String? = nil
    var lat: Double? = nil
    var lon: Double? = nil
    var image: String? = nil
    var theme: String? = nil
    var duration: Int? = nil
    var art: StoryArt? = nil
    var poll: ChatPoll? = nil
}

struct ChatPoll: Codable {
    let choices: [String]

    var isValid: Bool {
        (2...6).contains(choices.count)
            && choices.allSatisfy { !$0.isEmpty && $0.count <= 70 }
            && Set(choices.map { $0.lowercased() }).count == choices.count
    }
}

enum InteractionKind: String, Codable {
    case reaction, vote
}

enum ChatReaction: String, CaseIterable {
    case heart = "❤️", like = "👍", laugh = "😂", wow = "😮", sad = "😢", celebrate = "🎉"

    var title: String {
        switch self {
        case .heart: "Love"
        case .like: "Like"
        case .laugh: "Laugh"
        case .wow: "Surprised"
        case .sad: "Sad"
        case .celebrate: "Celebrate"
        }
    }
}

struct InteractionEnvelope: Decodable {
    let _id: String
    let from: String
    let target: String
    let kind: InteractionKind
    let box: Envelope
    let revision: Int
}

struct InteractionValue: Codable {
    let value: String?
}

struct ChatInteraction: Identifiable {
    let id: String
    let from: String
    let kind: InteractionKind
    let value: String?
    let revision: Int
}

struct StoryArt: Codable {
    var strokes: [StoryStroke] = []
    var stickers: [StorySticker] = []
    var isEmpty: Bool { strokes.isEmpty && stickers.isEmpty }
}

struct StoryStroke: Codable {
    let ink: StoryInk
    var points: [StoryPoint]
}

enum StoryInk: String, Codable, CaseIterable {
    case white, black, blue, pink, yellow, mint
}

struct StoryPoint: Codable {
    let x: Double
    let y: Double
}

struct StorySticker: Codable, Identifiable {
    var id = UUID()
    let emoji: String
    var point: StoryPoint
}

struct Message: Codable, Identifiable {
    let _id: String
    let from: String
    let time: Int64
    let box: Envelope
    var id: String { _id }
    var date: Date { Date(timeIntervalSince1970: Double(time) / 1000) }
}

struct OpenMessage: Identifiable {
    let message: Message
    let payload: Payload?
    var id: String { message.id }
}

struct Story: Codable, Identifiable {
    let _id: String
    let from: String
    let nonce: String
    let expires: String
    let box: Envelope
    var id: String { _id }
}

struct Session: Codable {
    let user: Member
    let vault: String
    let token: String?
}

struct StoredSession: Codable {
    let address: String
    let id: String
    let token: String
    let identity: PrivateIdentity
}

struct Credentials: Encodable {
    let email: String
    let auth: String
    let invite: String?
    let key: PublicIdentity?
    let vault: String?
}

struct ProfileChange: Encodable {
    let name: String
    let bio: String
    let avatar: String
}

struct PasswordChange: Encodable {
    let current: String
    let auth: String
    let vault: String
}

struct ConversationRequest: Encodable {
    let members: [String]
    let name: String
}

struct MessageRequest: Encodable {
    let box: Envelope
    var nonce: String? = nil
}

struct Signal: Codable, Identifiable {
    let _id: String
    let chat: String
    let call: String
    let from: String
    let to: String
    let type: String
    let data: Envelope
    var id: String { _id }
}

struct SignalRequest: Encodable {
    let to: String
    let call: String
    let type: String
    let data: Envelope
}

struct SignalData: Codable {
    var sdp: String? = nil
    var candidate: String? = nil
    var mid: String? = nil
    var index: Int32? = nil
    var video: Bool? = nil
}

struct IceServer: Codable {
    let urls: [String]
    let username: String?
    let credential: String?

    enum CodingKeys: String, CodingKey { case urls, username, credential }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let multiple = try? container.decode([String].self, forKey: .urls) {
            urls = multiple
        } else {
            urls = [try container.decode(String.self, forKey: .urls)]
        }
        username = try container.decodeIfPresent(String.self, forKey: .username)
        credential = try container.decodeIfPresent(String.self, forKey: .credential)
    }
}

struct AppError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}
