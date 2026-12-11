import SwiftUI
import UIKit

// Song mentions in an album's chat (2026-11-24, the user's design): type `@`,
// pick one of the album's songs from the list over the message box (typing
// narrows it; only a picked song becomes a link), and the message carries a
// link to the song (`SongMention`). In the thread the song is lit — a note,
// the name in semibold, its colour flowing as the phone tips — and tapping it
// goes to the album and plays the song.

// MARK: - The mention in a message

/// A mention's ink: one colour per side (the user's call, 11-24) — light blue
/// in your messages, silver in theirs — with a slow wave of a lighter shade
/// running through the letters as the phone tips, the way light runs along
/// metal. No hue changes along the wave: an earlier ice-into-mint read as blue
/// one moment and green the next. Nothing is set behind the name (no
/// background, and the wave is in the colour, not in where the letters sit).
/// In light mode their silver is a darker pewter: true silver would vanish
/// into the pale grey bubble.
nonisolated struct SongChipPalette: Equatable {
    var from: SIMD3<Double>
    var to: SIMD3<Double>
    /// How strong a phosphor bloom sits under the letters: for bright ink on
    /// a dark ground, and kept faint on the blue, where it hazes.
    var glow: Double

    func color(at t: Double) -> Color {
        let c = from + (to - from) * t
        return Color(red: c.x, green: c.y, blue: c.z)
    }

    static func forBubble(isMe: Bool, scheme: ColorScheme) -> SongChipPalette {
        if isMe {
            return SongChipPalette(from: [0.62, 0.85, 1.0], to: [0.86, 0.95, 1.0], glow: 0.3)
        }
        if scheme == .dark {
            return SongChipPalette(from: [0.68, 0.70, 0.74], to: [0.95, 0.96, 0.98], glow: 0.2)
        }
        return SongChipPalette(from: [0.34, 0.36, 0.40], to: [0.50, 0.52, 0.56], glow: 0)
    }
}

/// Marks the runs of a song mention for `SongMentionRenderer`.
nonisolated struct SongMentionRun: TextAttribute {}

/// Marks the room at the head of a mention where the renderer draws its note.
///
/// The note is drawn, not an `Image` in the text, because an image in a `Text`
/// throws its links' tap areas off: each one before a link moved that link's
/// hit region right of where it was drawn (found in the simulator, 11-24 —
/// the second song in a message only answered at its far end). Spaces don't,
/// and they can carry the link too, so the whole mention is tappable.
nonisolated struct SongMentionIcon: TextAttribute {}

/// Draws a message's text with each song mention lit: a note and the name,
/// semibold, in the palette's ink, its two colours flowing through the letters
/// as the phone tips — side to side, which stays steady with the phone upright
/// or flat — so the colour moves when the phone does and is still when it's
/// still. The letters stay where the text put them. The rest of the message is
/// drawn as it would be anyway. It also lights the playing track's name in an
/// album's tracklist (`PlayingTrackName`).
nonisolated struct SongMentionRenderer: TextRenderer, Animatable {
    /// Screen-plane gravity across the phone (`MotionShine.gravityX`): 0 level,
    /// toward ±1 as it tips onto either side.
    var tilt: Double
    var palette: SongChipPalette

    var animatableData: Double {
        get { tilt }
        set { tilt = newValue }
    }

    // No `displayPadding`, deliberately: with room asked for past the text's
    // bounds, links on a message's second line and below answered taps a word
    // to the right of where they were drawn — as if found in a layout that
    // much narrower, where the first line broke earlier (simulator, 11-24). So
    // the bloom has only the line's leading to spread into.

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        for line in layout {
            for run in line {
                if run[SongMentionRun.self] != nil {
                    drawLit(run, in: ctx)
                } else {
                    ctx.draw(run)
                }
            }
        }
    }

    private func drawLit(_ run: Text.Layout.Run, in ctx: GraphicsContext) {
        let bounds = run.typographicBounds.rect
        guard bounds.width > 0 else { return }
        let ink = flow(over: bounds)
        if palette.glow > 0 {
            var bloom = ctx
            bloom.addFilter(.blur(radius: 2.4))
            bloom.opacity = palette.glow
            drawInked(run, ink: ink, over: bounds, in: bloom)
        }
        drawInked(run, ink: ink, over: bounds, in: ctx)
    }

    /// The run's letters (or the note, in the room left for it), then the ink
    /// laid over them alone: the layer's own pixels take the colour.
    private func drawInked(_ run: Text.Layout.Run, ink: GraphicsContext.Shading, over bounds: CGRect, in ctx: GraphicsContext) {
        ctx.drawLayer { layer in
            if run[SongMentionIcon.self] != nil {
                drawNote(in: run.typographicBounds, ctx: layer)
            } else {
                layer.draw(run)
            }
            layer.blendMode = .sourceIn
            layer.fill(Path(bounds.insetBy(dx: -4, dy: -4)), with: ink)
        }
    }

    /// The ink across `rect`: the palette's two colours on a wave 64 pt long,
    /// its bands leaning a little off upright, and slid along by the tilt.
    /// It's measured in the text's own space, not the run's, so the pieces of
    /// one mention — the note, the name, the part that wrapped — share a wave.
    private func flow(over rect: CGRect) -> GraphicsContext.Shading {
        let angle = 0.35
        let axis = (x: cos(angle), y: sin(angle))
        let along = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
        ].map { Double($0.x) * axis.x + Double($0.y) * axis.y }
        let lo = along.reduce(.infinity, min)
        let hi = along.reduce(-.infinity, max)
        let phase = tilt * 7
        let count = min(48, max(2, Int((hi - lo) / 6) + 2))
        let stops = (0..<count).map { i -> Gradient.Stop in
            let u = Double(i) / Double(count - 1)
            let p = lo + (hi - lo) * u
            let t = 0.5 + 0.5 * sin(p / 64 * 2 * .pi + phase)
            return Gradient.Stop(color: palette.color(at: t), location: u)
        }
        return .linearGradient(
            Gradient(stops: stops),
            startPoint: CGPoint(x: axis.x * lo, y: axis.y * lo),
            endPoint: CGPoint(x: axis.x * hi, y: axis.y * hi)
        )
    }

    /// A semibold note, about cap height, at the head of its room and centred
    /// on the cap height.
    private func drawNote(in bounds: Text.Layout.TypographicBounds, ctx: GraphicsContext) {
        let configuration = UIImage.SymbolConfiguration(weight: .semibold)
        guard let symbol = UIImage(systemName: "music.note", withConfiguration: configuration) else { return }
        var note = ctx.resolve(Image(uiImage: symbol.withRenderingMode(.alwaysTemplate)))
        note.shading = .color(.white)
        let height = bounds.ascent * 0.78
        let width = note.size.width * height / max(note.size.height, 1)
        let centreY = bounds.origin.y - bounds.ascent * 0.37
        ctx.draw(note, in: CGRect(x: bounds.rect.minX + 0.5, y: centreY - height / 2, width: width, height: height))
    }
}

/// A chat message's text, its song mentions lit and linked to their songs.
/// The link is the song's own (`SongMention`); the thread's `openURL` handler
/// is what plays it.
struct ChatMessageText: View {
    let segments: [SongMention.Segment]
    /// The album's songs' current names by file ID. A mention whose song isn't
    /// here any more is plain bold text: there's nothing left to go to.
    let songNames: [String: String]
    /// Whose bubble it's in, which sets the ink (`SongChipPalette`).
    let isMe: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var subscribed = false
    @State private var isOnScreen = false
    private let motion = MotionShine.shared

    var body: some View {
        text
            .textRenderer(SongMentionRenderer(tilt: tilt, palette: palette))
            .tint(palette.color(at: 0))
            .animation(.easeOut(duration: 0.18), value: tilt)
            .onAppear { isOnScreen = true; syncMotion(to: true) }
            .onDisappear { isOnScreen = false; syncMotion(to: false) }
            .onChange(of: isFrozen) { _, _ in syncMotion(to: isOnScreen) }
    }

    private var palette: SongChipPalette { .forBubble(isMe: isMe, scheme: scheme) }

    private var text: Text {
        segments.reduce(Text(verbatim: "")) { text, segment in
            switch segment {
            case .text(let string):
                return Text("\(text)\(Text(verbatim: string))")
            case .song(let label, let trackId, let url):
                guard let name = songNames[trackId] else {
                    return Text("\(text)\(Text(verbatim: label).bold())")
                }
                // Room for the note (a figure space and a narrow one, neither
                // of which breaks, so the note never ends a line alone), then
                // the name: all of it the song's link, so the whole mention
                // answers a tap. See `SongMentionIcon` for why the note isn't
                // an image in the text.
                var room = AttributedString("\u{2007}\u{202F}")
                room.link = url
                var linked = AttributedString(name)
                linked.link = url
                // The weight sits on the name's own text, not on the mention
                // round it: set on the mention, taps on a later line landed a
                // few letters right of where the songs were drawn, as if found
                // in a layout where the songs were narrower.
                let mention = Text("\(Text(room).fontWeight(.semibold).customAttribute(SongMentionIcon()))\(Text(linked).fontWeight(.semibold))")
                    .foregroundStyle(palette.color(at: 0))
                    .customAttribute(SongMentionRun())
                return Text("\(text)\(mention)")
            }
        }
    }

    private var tilt: Double { isFrozen ? 0 : motion.gravityX }

    /// Reduce Motion, or Low Power Mode — `GlassRim`'s rule: the ink holds
    /// still, level.
    private var isFrozen: Bool { reduceMotion || PowerState.shared.isLowPower }

    /// `GlassRim`'s funnel: one subscription while on screen, never two, never
    /// released twice.
    private func syncMotion(to want: Bool) {
        let want = want && !isFrozen
        guard want != subscribed else { return }
        subscribed = want
        if want { motion.addConsumer() } else { motion.removeConsumer() }
    }
}

// MARK: - Picking a song

/// The songs an `@` can name, narrowing as you type: over the message box, a
/// row a song.
struct SongMentionPicker: View {
    let tracks: [Track]
    let onPick: (Track) -> Void

    private static let rowHeight: CGFloat = 44

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(tracks, id: \.googleFileId) { track in
                    Button { onPick(track) } label: { row(track) }
                        .buttonStyle(PickerRowStyle())
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: Self.rowHeight * min(CGFloat(tracks.count), 4.5))
        .clipShape(shape)
        .glassEffect(.regular, in: shape)
    }

    private func row(_ track: Track) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "music.note")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Phosphor.lit)
                .frame(width: 18)
            Text(track.displayName)
                .font(.uiBody)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if let seconds = track.durationSeconds, seconds.isFinite, seconds > 0 {
                Text(Duration.seconds(seconds.rounded()), format: .time(pattern: .minuteSecond))
                    .font(.readout(11))
                    .foregroundStyle(Phosphor.dim)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
    }

    private struct PickerRowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background(Color.primary.opacity(configuration.isPressed ? 0.1 : 0))
        }
    }
}

// MARK: - The message box

/// A mention in the message box, carried on its characters as an attribute.
/// One object per mention, so two side by side stay two.
final class SongMentionToken: NSObject {
    let trackId: String
    let name: String

    init(trackId: String, name: String) {
        self.trackId = trackId
        self.name = name
    }
}

extension NSAttributedString.Key {
    static let songMention = NSAttributedString.Key("AdditSongMention")
}

/// The chat's message box: what's in it, as the message it will send, and the
/// `@` being typed, if there is one.
///
/// Driven by calls (`clear`, `restore`, `insertSong`) rather than a binding.
/// A binding into a `UITextView` can arrive a keystroke behind and, written
/// back, drop what was typed since — the rename prompt lost most of a name that
/// way.
@Observable
final class ChatComposer {
    /// The message as it'll be sent: what was typed, each song as
    /// `SongMention` writes it.
    private(set) var wireText = ""
    /// What follows an `@` the caret is in, while it could still name a song.
    private(set) var mentionQuery: String?
    private(set) var isFocused = false

    @ObservationIgnored let folderId: String
    @ObservationIgnored fileprivate weak var textView: UITextView?
    /// Where the `@…` being typed sits, for the song that replaces it.
    @ObservationIgnored private var queryRange: NSRange?
    @ObservationIgnored fileprivate let style = ComposerStyle()

    init(folderId: String) {
        self.folderId = folderId
    }

    var hasContent: Bool { !wireText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func clear() { replaceAll(with: "") }

    /// Puts a message back, songs and all (a send that failed).
    func restore(_ wire: String) { replaceAll(with: wire) }

    /// Swaps the `@…` being typed for `track`.
    func insertSong(_ track: Track) {
        guard let view = textView, let range = queryRange,
              NSMaxRange(range) <= view.textStorage.length else { return }
        let piece = NSMutableAttributedString(
            attributedString: style.mention(name: track.displayName, trackId: track.googleFileId))
        piece.append(NSAttributedString(string: " ", attributes: style.base))
        view.textStorage.replaceCharacters(in: range, with: piece)
        view.selectedRange = NSRange(location: range.location + piece.length, length: 0)
        view.typingAttributes = style.base
        didEdit(view)
    }

    private func replaceAll(with wire: String) {
        wireText = wire
        guard let view = textView else { return }
        view.attributedText = style.attributed(fromWire: wire, folderId: folderId)
        view.typingAttributes = style.base
        view.selectedRange = NSRange(location: view.textStorage.length, length: 0)
        didEdit(view)
    }

    // MARK: The text view's side

    fileprivate func attach(_ view: UITextView) {
        textView = view
        view.attributedText = style.attributed(fromWire: wireText, folderId: folderId)
        view.typingAttributes = style.base
    }

    fileprivate func didEdit(_ view: UITextView) {
        let wire = style.wire(from: view.textStorage, folderId: folderId)
        if wire != wireText { wireText = wire }
        updateQuery(view)
        view.invalidateIntrinsicContentSize()
    }

    fileprivate func focusChanged(_ focused: Bool, in view: UITextView) {
        isFocused = focused
        updateQuery(view)
    }

    fileprivate func selectionChanged(_ view: UITextView) {
        let selection = view.selectedRange
        // A caret can't stand inside a song; it goes to the song's end.
        if selection.length == 0, let song = mentionRange(at: selection.location, in: view.textStorage),
           song.location < selection.location {
            view.selectedRange = NSRange(location: NSMaxRange(song), length: 0)
            return
        }
        // Typing next to a song isn't part of it.
        view.typingAttributes = style.base
        updateQuery(view)
    }

    /// A song is one thing: an edit that reaches into it takes all of it, and
    /// typing that lands inside it goes after it instead.
    fileprivate func shouldChange(_ view: UITextView, in range: NSRange, to replacement: String) -> Bool {
        guard view.markedTextRange == nil else { return true }
        let storage = view.textStorage
        var start = range.location
        var end = NSMaxRange(range)
        if range.length > 0 {
            if let song = mentionRange(at: start, in: storage) { start = min(start, song.location) }
            if let song = mentionRange(at: end - 1, in: storage) { end = max(end, NSMaxRange(song)) }
        } else if let song = mentionRange(at: start, in: storage), song.location < start {
            start = NSMaxRange(song)
            end = start
        }
        let whole = NSRange(location: start, length: end - start)
        guard whole != range else { return true }
        storage.replaceCharacters(in: whole, with: NSAttributedString(string: replacement, attributes: style.base))
        view.selectedRange = NSRange(location: start + (replacement as NSString).length, length: 0)
        didEdit(view)
        return false
    }

    private func mentionRange(at index: Int, in storage: NSAttributedString) -> NSRange? {
        guard index >= 0, index < storage.length else { return nil }
        var range = NSRange()
        let whole = NSRange(location: 0, length: storage.length)
        guard storage.attribute(.songMention, at: index, longestEffectiveRange: &range, in: whole) != nil else {
            return nil
        }
        return range
    }

    /// An `@` opens a song when it starts the message or follows a space (so an
    /// address doesn't), and stays open while the caret is on the same line and
    /// the text since it doesn't start with a space.
    private func updateQuery(_ view: UITextView) {
        var found: NSRange?
        let selection = view.selectedRange
        let string = view.textStorage.string as NSString
        if isFocused, selection.length == 0 {
            var index = selection.location - 1
            let floor = max(0, selection.location - 80)
            while index >= floor {
                if mentionRange(at: index, in: view.textStorage) != nil { break }
                let character = string.character(at: index)
                if character == 0x0A || character == 0x0D { break }
                if character == 0x40 {   // @
                    let opens = index == 0
                        || isSpace(string.character(at: index - 1))
                        || mentionRange(at: index - 1, in: view.textStorage) != nil
                    if opens { found = NSRange(location: index, length: selection.location - index) }
                    break
                }
                index -= 1
            }
        }
        var query = found.map { string.substring(with: NSRange(location: $0.location + 1, length: $0.length - 1)) }
        if query?.first?.isWhitespace == true { query = nil; found = nil }
        queryRange = found
        if mentionQuery != query { mentionQuery = query }
    }

    private func isSpace(_ character: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(character) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}

/// How the message box sets its text, and its songs: the app's body type, and
/// a song in the kit's ice (the scheme's own, here — the box isn't dark) after
/// a note.
fileprivate struct ComposerStyle {
    let body = UIFont.app(17, relativeTo: .body)
    let bold = UIFont.app(17, weight: .semibold, relativeTo: .body)
    let ice = UIColor(Phosphor.lit)

    var base: [NSAttributedString.Key: Any] {
        [.font: body, .foregroundColor: UIColor.label]
    }

    func mention(name: String, trackId: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let configuration = UIImage.SymbolConfiguration(font: bold, scale: .small)
        if let note = UIImage(systemName: "music.note", withConfiguration: configuration)?
            .withTintColor(ice, renderingMode: .alwaysOriginal) {
            let attachment = NSTextAttachment(image: note)
            attachment.bounds = CGRect(x: 0, y: (bold.capHeight - note.size.height) / 2,
                                       width: note.size.width, height: note.size.height)
            out.append(NSAttributedString(attachment: attachment))
        }
        out.append(NSAttributedString(string: "\u{202F}" + name))
        out.addAttributes([
            .font: bold,
            .foregroundColor: ice,
            .songMention: SongMentionToken(trackId: trackId, name: name),
        ], range: NSRange(location: 0, length: out.length))
        return out
    }

    func wire(from text: NSAttributedString, folderId: String) -> String {
        var out = ""
        let string = text.string as NSString
        text.enumerateAttribute(.songMention, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let token = value as? SongMentionToken,
               let encoded = SongMention.encode(name: token.name, trackId: token.trackId, folderId: folderId) {
                out += encoded
            } else {
                out += string.substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
            }
        }
        return out
    }

    func attributed(fromWire wire: String, folderId: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for segment in SongMention.segments(in: wire, folderId: folderId) {
            switch segment {
            case .text(let string):
                out.append(NSAttributedString(string: string, attributes: base))
            case .song(let name, let trackId, _):
                out.append(mention(name: name, trackId: trackId))
            }
        }
        return out
    }
}

/// The message box's text view: grows a line at a time up to `maxLines`, then
/// scrolls. Everything it does goes through its `ChatComposer`.
struct ChatComposerField: UIViewRepresentable {
    let composer: ChatComposer

    static let maxLines = 5

    func makeCoordinator() -> Coordinator { Coordinator(composer) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = composer.style.body
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.showsVerticalScrollIndicator = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        composer.attach(view)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let needed = ceil(view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let cap = ceil((view.font ?? composer.style.body).lineHeight * CGFloat(Self.maxLines))
        let scrolls = needed > cap
        if view.isScrollEnabled != scrolls { view.isScrollEnabled = scrolls }
        return CGSize(width: width, height: min(needed, cap))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        let composer: ChatComposer

        init(_ composer: ChatComposer) { self.composer = composer }

        func textViewDidChange(_ view: UITextView) { composer.didEdit(view) }
        func textViewDidChangeSelection(_ view: UITextView) { composer.selectionChanged(view) }
        func textViewDidBeginEditing(_ view: UITextView) { composer.focusChanged(true, in: view) }
        func textViewDidEndEditing(_ view: UITextView) { composer.focusChanged(false, in: view) }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            composer.shouldChange(view, in: range, to: text)
        }
    }
}
