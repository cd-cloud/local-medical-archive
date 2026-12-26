import Foundation

struct ExamItemPair: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id: UUID
    var item: String
    var result: String

    init(id: UUID = UUID(), item: String = "", result: String = "") {
        self.id = id
        self.item = item
        self.result = result
    }

    enum CodingKeys: String, CodingKey {
        case id, item, result
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.item = try c.decodeIfPresent(String.self, forKey: .item) ?? ""
        self.result = try c.decodeIfPresent(String.self, forKey: .result) ?? ""
    }
}
