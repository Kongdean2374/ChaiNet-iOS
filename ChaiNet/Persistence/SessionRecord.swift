import Foundation
import SwiftData

@Model
final class SessionRecord {
    @Attribute(.unique) var id: UUID
    var startedAt: Date
    var mode: String
    var status: String
    var isSimulated: Bool
    @Attribute(.externalStorage) var rawJSON: Data

    init(result: SessionResult) throws {
        self.id = result.id
        self.startedAt = result.startedAt
        self.mode = result.mode.rawValue
        self.status = result.status.rawValue
        self.isSimulated = result.isSimulated
        self.rawJSON = try JSONEncoder().encode(result)
    }

    var result: SessionResult? { try? JSONDecoder().decode(SessionResult.self, from: rawJSON) }
}
