import Foundation

/// What the arrange menu's ellipsis can sort the grid in view by.
enum ArrangeSortKey {
    case color
    case artist
    case title
}

/// A–Z orders for the arrange menu. Pure, so it's checkable without a library.
enum AlphabeticalSort {
    /// Indices into the given albums, first to last.
    ///
    /// Finder's comparison (`localizedStandardCompare`): case- and
    /// accent-blind, numbers by value, so "Take 2" comes before "Take 10".
    /// By artist, a leading "The" is passed over, as music libraries do
    /// ("The Quiet Engines" files under Q), and one artist's albums run A–Z
    /// by title. Albums with no artist go after everything else. Ties keep
    /// their current order.
    static func order(titles: [String], artists: [String?], by key: ArrangeSortKey) -> [Int] {
        let titleKeys = titles.map { clean($0) }
        let artistKeys = artists.map { $0.flatMap(clean).map(withoutArticle) }
        return titles.indices.sorted { a, b in
            let byArtist = compare(artistKeys[a], artistKeys[b])
            let byTitle = compare(titleKeys[a], titleKeys[b])
            let ordered = key == .title ? [byTitle, byArtist] : [byArtist, byTitle]
            for result in ordered where result != .orderedSame {
                return result == .orderedAscending
            }
            return a < b
        }
    }

    /// Nil for a blank name, so it sorts as missing rather than first.
    private static func clean(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func withoutArticle(_ name: String) -> String {
        guard name.count > 4, name.lowercased().hasPrefix("the ") else { return name }
        return String(name.dropFirst(4)).trimmingCharacters(in: .whitespaces)
    }

    /// Missing names last.
    private static func compare(_ a: String?, _ b: String?) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): .orderedSame
        case (nil, _): .orderedDescending
        case (_, nil): .orderedAscending
        case let (a?, b?): a.localizedStandardCompare(b)
        }
    }
}
