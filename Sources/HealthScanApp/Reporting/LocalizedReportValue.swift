import Foundation

/// Business logic uses enum cases. Reports keep the existing Chinese schema values,
/// while the UI can display the current language independently.
protocol LocalizedReportValue: RawRepresentable, CaseIterable, Codable, Hashable where RawValue == String {}

extension LocalizedReportValue {
    var title: String { L10n.text(rawValue) }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let result = Self.allCases.first(where: { L10n.source($0.rawValue) == value }) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown \(Self.self): \(value)")
        }
        self = result
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(L10n.source(rawValue))
    }
}
