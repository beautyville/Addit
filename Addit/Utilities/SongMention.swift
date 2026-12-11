import Foundation

/// A song named in an album's chat: how a message carries it, and how it's
/// read back out (2026-11-24).
///
/// A chat message is a Drive comment on the album's `.addit-data`, and a
/// comment is plain text — shown as plain text by Drive's own UI, and by any
/// Addit from before mentions. So a mention is written as the song's own share
/// link inside a Markdown-style label:
///
///     [Reverb Tax (Sunday Edit)](https://hollowpoint.tv/a/g/<folderId>?t=<fileId>)
///
/// - Read raw, that's a song name and a link that works: it's an ordinary song
///   link (`AlbumShareLink`), so following it opens the album at the song.
/// - Addit follows the file ID, not the name. The label is only the fallback
///   for a song that's gone from the album; a song renamed since the message
///   was sent shows its new name.
/// - The link carries the folder and the track and nothing else — no `n=`. The
///   name is in the label already, and a link that can't contain `(`, `)` or
///   whitespace is what lets the label's closing parenthesis be found without
///   any escaping in the URL. Only the label is escaped (`\`, `[`, `]`).
enum SongMention {
    enum Segment: Equatable {
        case text(String)
        /// `name` is the label the message was sent with.
        case song(name: String, trackId: String, url: URL)
    }

    /// The link a mention of `trackId` points at.
    static func link(trackId: String, folderId: String, source: StorageSource = .googleDrive) -> URL? {
        AlbumShareLink(source: source, folderId: folderId, name: nil, trackFileId: trackId).url
    }

    /// The mention as a message carries it, or `nil` for an album that can't
    /// be linked to (a local one).
    static func encode(name: String, trackId: String, folderId: String,
                       source: StorageSource = .googleDrive) -> String? {
        guard let url = link(trackId: trackId, folderId: folderId, source: source) else { return nil }
        var label = ""
        for character in name {
            switch character {
            case "\\", "[", "]":
                label.append("\\")
                label.append(character)
            case "\n", "\r":
                label.append(" ")
            default:
                label.append(character)
            }
        }
        return "[\(label)](\(url.absoluteString))"
    }

    /// A message split into its text and the songs it names in the album with
    /// `folderId`. A link to a song anywhere else stays text, as it was typed.
    static func segments(in content: String, folderId: String) -> [Segment] {
        guard content.contains("](https://\(AlbumShareLink.host)/") else { return [.text(content)] }

        var segments: [Segment] = []
        var pending = ""
        var rest = content[...]
        while let match = rest.firstMatch(of: pattern) {
            pending += rest[rest.startIndex..<match.range.lowerBound]
            if let url = URL(string: String(match.output.2)),
               let link = AlbumShareLink(url: url),
               link.folderId == folderId,
               let trackId = link.trackFileId {
                if !pending.isEmpty { segments.append(.text(pending)) }
                pending = ""
                segments.append(.song(name: unescape(match.output.1), trackId: trackId, url: url))
            } else {
                pending += rest[match.range]
            }
            rest = rest[match.range.upperBound...]
        }
        pending += rest
        if !pending.isEmpty { segments.append(.text(pending)) }
        return segments
    }

    /// `[label](https://hollowpoint.tv/…)`: a label of escaped or ordinary
    /// characters on one line, then a link with no whitespace or parentheses.
    private static let pattern: Regex<(Substring, Substring, Substring)> = {
        let host = NSRegularExpression.escapedPattern(for: AlbumShareLink.host)
        let source = #"\[((?:\\.|[^\\\]\n])+)\]\((https://"# + host + #"/[^\s()]+)\)"#
        return try! Regex(source, as: (Substring, Substring, Substring).self)
    }()

    private static func unescape(_ label: Substring) -> String {
        var out = ""
        var escaped = false
        for character in label {
            if escaped {
                out.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                out.append(character)
            }
        }
        return out
    }
}
