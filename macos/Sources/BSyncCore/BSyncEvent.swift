import Foundation

public enum BSyncEventType: String, Codable, Sendable {
    case notification
    case call
    case callEnded = "call_ended"
}

public struct BSyncEvent: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let type: BSyncEventType
    public let appName: String
    public let title: String
    public let body: String
    public let timestamp: Int64
    public let token: String?

    public init(
        id: String,
        type: BSyncEventType,
        appName: String,
        title: String,
        body: String,
        timestamp: Int64,
        token: String? = nil
    ) {
        self.id = id
        self.type = type
        self.appName = appName
        self.title = title
        self.body = body
        self.timestamp = timestamp
        self.token = token
    }
}
