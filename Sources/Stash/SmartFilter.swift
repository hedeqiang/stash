import SwiftUI

/// A saved rule, not an item list. It stays local even when history sync is on.
struct SmartFilter: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = ""
    var source: String?
    var kind: Kind?
    var requiresOCR = false
    var favoritesOnly = false

    var hasCriteria: Bool { source != nil || kind != nil || requiresOCR || favoritesOnly }

    var summary: String {
        var fields = [String]()
        if let source { fields.append(source) }
        if let kind { fields.append(kind.title) }
        if requiresOCR { fields.append(L("Text in image", "图片含文字")) }
        if favoritesOnly { fields.append(L("Favorites", "收藏")) }
        return fields.joined(separator: " · ")
    }

    func validated(against all: [SmartFilter]) throws -> SmartFilter {
        var result = self
        result.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.name.isEmpty, !result.name.contains(where: \.isNewline) else {
            throw StorageError(L("Enter a filter name.", "请输入筛选名称。"))
        }
        guard hasCriteria, source?.isEmpty != true, !requiresOCR || kind?.isPicture != false else {
            throw StorageError(L("Choose at least one matching condition.", "请至少选择一个有效条件。"))
        }
        guard !all.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(result.name) == .orderedSame }) else {
            throw StorageError(L("That filter name is already in use.", "该筛选名称已存在。"))
        }
        return result
    }

    static func from(_ source: String) -> SmartFilter {
        SmartFilter(name: L("From ", "来自 ") + source, source: source)
    }
}
