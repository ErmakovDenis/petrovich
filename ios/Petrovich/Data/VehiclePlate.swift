import Foundation

/// Гос. номер из имени машины — как Android `VehiclePlate`.
enum VehiclePlate {
    private static let letters = "АВЕКМНОРСТУХABEKMHOPCTYX"
    private static let lookalike: [Character: Character] = [
        "A": "А", "B": "В", "E": "Е", "K": "К", "M": "М", "H": "Н",
        "O": "О", "P": "Р", "C": "С", "T": "Т", "Y": "У", "X": "Х",
    ]

    private static let inName = try! NSRegularExpression(
        pattern: "(?<![А-Яа-яA-Za-z0-9])([\(letters)])\\s*(\\d{3})\\s*([\(letters)]{2})(?:\\s*(\\d{2,3}))?(?![А-Яа-яA-Za-z0-9])",
        options: [.caseInsensitive]
    )
    private static let gnInName = try! NSRegularExpression(
        pattern: "(?:^|[\\s(])гн\\s*[:.\\-]?\\s*(\\d{3,6})(?=\\s*[)]|$|[\\s,;])",
        options: [.caseInsensitive]
    )
    private static let specialInName = try! NSRegularExpression(
        pattern: "(?<![А-Яа-яA-Za-z0-9])(\\d{3,4})\\s*([\(letters)]{2})\\s*(\\d{2,3})(?![А-Яа-яA-Za-z0-9])",
        options: [.caseInsensitive]
    )

    static func fromName(_ name: String) -> String? {
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        if let m = inName.firstMatch(in: name, options: [], range: range), m.numberOfRanges >= 4 {
            let g1 = group(m, 1, in: name)
            let g2 = group(m, 2, in: name)
            let g3 = group(m, 3, in: name)
            let g4 = m.numberOfRanges > 4 ? group(m, 4, in: name) : ""
            return normalize(g1 + g2 + g3 + g4)
        }
        if let m = specialInName.firstMatch(in: name, options: [], range: range), m.numberOfRanges >= 4 {
            return normalize(group(m, 1, in: name) + group(m, 2, in: name) + group(m, 3, in: name))
        }
        if let m = gnInName.firstMatch(in: name, options: [], range: range), m.numberOfRanges >= 2 {
            return group(m, 1, in: name)
        }
        return nil
    }

    static func normalize(_ plate: String) -> String {
        plate.trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .map { lookalike[$0] ?? $0 }
            .filter { !$0.isWhitespace }
            .map(String.init)
            .joined()
    }

    /// Короткое имя для пушей: номер или исходное имя.
    static func shortName(from vehicleName: String) -> String {
        fromName(vehicleName) ?? vehicleName
    }

    private static func group(_ match: NSTextCheckingResult, _ idx: Int, in text: String) -> String {
        guard let r = Range(match.range(at: idx), in: text) else { return "" }
        return String(text[r])
    }
}

extension Vehicle {
    var resolvedPlate: String? {
        if let plate, !plate.isEmpty { return VehiclePlate.normalize(plate) }
        return VehiclePlate.fromName(name)
    }

    var displayName: String {
        if let p = resolvedPlate { return "\(p) · \(name)" }
        return name
    }
}
