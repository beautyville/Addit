import SwiftUI

/// The card the number-wheel popup wears: title, optional message, the wheel,
/// and the hairline-split Cancel/confirm row, shaped like a system alert.
///
/// Both popups wore it until the text prompts moved onto the keyboard
/// (`PromptSheet`, 2026-11-24). The wheel has no keyboard to ride, so it
/// kept the card.
///
/// `PromptButtonStyle` is what the row is really for; see its own comment.
private struct PromptCard<Content: View>: View {
    let title: String
    let message: String?
    let saveTitle: String
    let onSave: () -> Void
    let dismiss: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Text(title)
                    .font(.uiHeadline)
                    .multilineTextAlignment(.center)

                if let message {
                    Text(message)
                        .font(.uiFootnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                content()
            }
            .padding(.horizontal, 16)
            .padding(.top, 19)
            .padding(.bottom, 16)

            Divider()

            HStack(spacing: 0) {
                Button("Cancel") { dismiss() }
                    .buttonStyle(PromptButtonStyle())
                Divider()
                Button(saveTitle) { onSave() }
                    .buttonStyle(PromptButtonStyle(weight: .semibold))
            }
            .frame(height: 44)
        }
        .frame(width: 270)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.30), radius: 24, y: 8)
    }
}

// MARK: - Text prompt

/// A text-entry prompt — the app's rename and description prompts — drawn as
/// a sheet riding on the keyboard, its rounded top standing out from under it
/// (2026-11-24, the user's design).
///
/// It replaced a card shaped like a system alert, whose one-line field cut a
/// long name off and made you scroll sideways through it to read the rest.
/// Here the field wraps: the whole name shows, on as many lines as it takes
/// (up to `PromptTextView.maxLines`, past which it scrolls).
///
/// Two things carried over from the alert-shaped card, and both still matter:
/// - It draws its own buttons. `UIAlertController`'s actions fire for a
///   finger that merely *drags onto* them, so selecting text in an alert's
///   field and sliding past its edge landed on Cancel and threw the edit
///   away. A SwiftUI `Button` only fires for a touch that went down inside it.
/// - A name comes up selected, ready to overtype. A description doesn't:
///   prose is usually amended, not replaced, and arriving with the whole
///   thing selected makes the next keystroke destructive.
private struct PromptSheet<Subject>: View {
    let title: String
    let message: String?
    let placeholder: String
    let multiline: Bool
    let saveTitle: String
    let subject: Subject
    @Binding var text: String
    let onSave: (Subject) -> Void
    let dismiss: () -> Void

    @Environment(ThemeService.self) private var themeService

    /// How far the sheet's surface runs on down behind the keyboard. It's
    /// what makes the sheet read as coming out from under the keyboard rather
    /// than sitting on it; anything past the keyboard's own height will do.
    private static var underKeyboard: CGFloat { 600 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            field
            if let message {
                Text(message)
                    .font(.uiFootnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            PromptSheetSurface()
                .padding(.bottom, -Self.underKeyboard)
        }
    }

    private var header: some View {
        ZStack {
            Text(title)
                .font(.uiSubheadline.weight(.semibold))
                .lineLimit(1)
                // Clear of the buttons either side, so a long title truncates
                // rather than running under them.
                .padding(.horizontal, 96)

            // Apple's own Liquid Glass buttons (the user's ask, 2026-11-24).
            HStack {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .accessibilityLabel("Cancel")

                Spacer(minLength: 0)

                // A checkmark, not the word (the user's ask, 2026-11-24);
                // the word is still what VoiceOver says.
                Button(action: save) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .tint(themeService.accentColor.legibleUnderWhiteLabel)
                .accessibilityLabel(saveTitle)
            }
        }
    }

    private var field: some View {
        let font = PromptTextView.font(multiline: multiline)
        return PromptTextView(
            text: $text,
            font: font,
            tint: UIColor(themeService.accentColor),
            allowsNewlines: multiline,
            selectsAllOnFocus: !multiline,
            onReturn: save
        )
        .overlay(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(Font(font as CTFont))
                    .foregroundStyle(.tertiary)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func save() {
        onSave(subject)
        dismiss()
    }
}

/// The sheet's body: rounded across the top, square below, where the keyboard
/// covers it, with a still hairline round it that catches the light along
/// the top.
///
/// Not the kit's `GlassRim`, which it wore at first. That rim's highlight
/// follows the phone's tilt, redrawn into a layer of its own many times a
/// second, and on the phone it went up ahead of the sheet ("the outline
/// thing is still not attached to the sheet", 2026-11-24) — while in the
/// simulator, which has no tilt to follow, it kept up. A rim on something
/// that moves this far has to be drawn with it, so this one is a plain
/// stroke.
private struct PromptSheetSurface: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 32, topTrailingRadius: 32, style: .continuous)
        let lit = colorScheme == .dark ? Color.white.opacity(0.32) : Color.black.opacity(0.10)
        let rest = GlassRim<UnevenRoundedRectangle>.hairline(colorScheme)
        shape
            .fill(.regularMaterial)
            .overlay {
                GeometryReader { proxy in
                    // Bright at the top edge, down to the kit's hairline
                    // within the first few points of the sides.
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [lit, rest],
                            startPoint: .top,
                            endPoint: UnitPoint(x: 0.5, y: min(1, 48 / max(proxy.size.height, 1)))
                        ),
                        lineWidth: 1
                    )
                }
            }
            .shadow(color: .black.opacity(0.22), radius: 18, y: -2)
    }
}

/// The prompt's field: a `UITextView` that wraps, grows a line at a time up to
/// `maxLines`, and then scrolls.
///
/// A `UITextView` rather than a SwiftUI `TextField(axis: .vertical)` for the
/// Return key. On a name, Return saves, and it has to do that without the
/// newline ever reaching the text: the name comes up selected, so a newline
/// let in would replace the whole of it, and saving then would save it
/// empty. Only the text view's delegate sees a keystroke before it lands.
private struct PromptTextView: UIViewRepresentable {
    @Binding var text: String
    let font: UIFont
    let tint: UIColor
    let allowsNewlines: Bool
    let selectsAllOnFocus: Bool
    let onReturn: () -> Void

    /// Lines shown before the field scrolls. A name never gets near it; a
    /// long description does.
    static let maxLines = 8

    /// A name in the app family's medium at the title-3 size, so it reads as
    /// the thing being named; a description at body size, as prose.
    static func font(multiline: Bool) -> UIFont {
        multiline
            ? .app(17, relativeTo: .body)
            : .app(20, weight: .medium, relativeTo: .title3)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> FocusingTextView {
        let view = FocusingTextView()
        view.delegate = context.coordinator
        view.font = font
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.tintColor = tint
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.showsVerticalScrollIndicator = false
        view.returnKeyType = allowsNewlines ? .default : .done
        view.text = text
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: FocusingTextView, context: Context) {
        context.coordinator.parent = self
        view.tintColor = tint
        // Only while it isn't being typed in. While it is, the text view owns
        // the text: an update can arrive carrying the binding a keystroke
        // behind, and writing that back drops whatever was typed since (fast
        // typing lost most of a name this way in the simulator).
        if !view.isFirstResponder, view.text != text {
            view.text = text
            view.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: FocusingTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let needed = ceil(view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let cap = ceil((view.font ?? font).lineHeight * CGFloat(Self.maxLines))
        let scrolls = needed > cap
        if view.isScrollEnabled != scrolls { view.isScrollEnabled = scrolls }
        return CGSize(width: width, height: min(needed, cap))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: PromptTextView

        init(_ parent: PromptTextView) { self.parent = parent }

        func textViewDidBeginEditing(_ view: UITextView) {
            guard parent.selectsAllOnFocus else { return }
            // Deferred a runloop turn: selecting inside didBeginEditing is
            // undone by the system putting the caret at the end.
            DispatchQueue.main.async { view.selectAll(nil) }
        }

        func textViewDidChange(_ view: UITextView) {
            parent.text = view.text
            // A new line, or one fewer: the field's height follows.
            view.invalidateIntrinsicContentSize()
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
            guard !parent.allowsNewlines, replacement.rangeOfCharacter(from: .newlines) != nil else { return true }
            if replacement == "\n" {
                let onReturn = parent.onReturn
                DispatchQueue.main.async { onReturn() }
                return false
            }
            // Pasted text with line breaks in it: a name is one line, so the
            // breaks become spaces.
            let flat = replacement
                .components(separatedBy: .newlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if let start = view.position(from: view.beginningOfDocument, offset: range.location),
               let end = view.position(from: start, offset: range.length),
               let span = view.textRange(from: start, to: end) {
                view.replace(span, withText: flat)
                textViewDidChange(view)
            }
            return false
        }
    }
}

/// Takes the keyboard as soon as it's on screen. Deferred a runloop turn: on
/// the pass that puts it in the window it isn't in the responder chain yet,
/// and the request would be dropped.
private final class FocusingTextView: UITextView {
    private var askedForFocus = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !askedForFocus else { return }
        askedForFocus = true
        DispatchQueue.main.async { [weak self] in _ = self?.becomeFirstResponder() }
    }
}

/// An alert-style action: fills its half of the row, tints while held.
///
/// The press highlight is the visible half of the fix — it appears only when
/// a finger goes down on the button, so a finger that merely slides across on
/// its way out of the text field never lights anything up, and nothing fires
/// when it lifts.
private struct PromptButtonStyle: ButtonStyle {
    var weight: Font.Weight = .regular

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.uiBody.weight(weight))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .background(Color.primary.opacity(configuration.isPressed ? 0.10 : 0))
    }
}

/// Presents `PromptSheet` on the keyboard, and moves it with the keyboard.
///
/// The sheet's place comes from the same layout pass that makes room for the
/// keyboard, so it rides the keyboard's own animation, both ways. It starts
/// hidden below the screen, a sheet's height lower than its place, and that
/// offset closes over the same animation, so it comes out from behind the
/// keyboard as the keyboard rises, attached the whole way (2026-11-24). The
/// first cut slid in on an animation of its own, faster than the keyboard,
/// and was seen running ahead of it — "it looks detached".
///
/// Going, it can't ride the keyboard down: layout lets go of the keyboard
/// the moment it's told to hide, ~0.15 s before it starts to move, and
/// without an animation (seen frame by frame in the simulator), so the
/// sheet vanished above a keyboard still standing there. Instead the sheet
/// slides back down behind the keyboard while the keyboard holds still,
/// and only then is the keyboard let go.
private struct PromptSheetModifier<Subject>: ViewModifier {
    let title: String
    @Binding var isPresented: Bool
    let subject: Subject?
    let message: String?
    let placeholder: String
    @Binding var text: String
    let multiline: Bool
    let saveTitle: String
    let onSave: (Subject) -> Void

    /// On its way out: the keyboard is going down and the sheet with it. The
    /// sheet stays mounted until it's out of sight, then `isPresented` goes.
    @State private var closing = false
    /// Whether the keyboard is up, as the sheet's last layout saw it.
    @State private var keyboardUp = false
    /// No keyboard came — a hardware keyboard — so the sheet comes up on its
    /// own, to the bottom of the screen.
    @State private var standsAlone = false
    /// The sheet's height: how far below its place it waits.
    @State private var sheetHeight: CGFloat = 0
    /// Gone back down behind the keyboard, on the way out.
    @State private var sunk = false

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack {
                    if isPresented && !closing {
                        Color.black.opacity(0.25)
                            .ignoresSafeArea()
                            // Swallows every touch aimed at the screen behind.
                            // Deliberately not a dismiss target: the sheet
                            // holds an edit, and a stray tap shouldn't throw
                            // it away.
                            .onTapGesture {}
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.25), value: isPresented && !closing)
            }
            .overlay {
                if isPresented, let subject {
                    GeometryReader { proxy in
                        let docked = Self.window.height - proxy.frame(in: .global).maxY > 80
                        let shown = docked || standsAlone
                        PromptSheet(
                            title: title,
                            message: message,
                            placeholder: placeholder,
                            multiline: multiline,
                            saveTitle: saveTitle,
                            subject: subject,
                            text: $text,
                            onSave: onSave,
                            dismiss: close
                        )
                        .allowsHitTesting(!closing)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sheetHeight = $0 }
                        .padding(.bottom, standsAlone && !docked ? Self.window.bottomInset : 0)
                        // Unmeasured, it waits well clear; measured, exactly
                        // its height (and its shadow) below its place.
                        .offset(y: shown && !sunk ? 0 : (sheetHeight > 0 ? sheetHeight + 40 : 1000))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .onChange(of: docked, initial: true) { _, now in keyboardUp = now }
                    }
                    // Down to the keyboard's top, and no higher: the screens
                    // that use this reserve a band at the bottom for the mini
                    // player (`safeAreaInset`), and that band rides up on the
                    // keyboard too, so respecting it would float the sheet a
                    // band's height clear of the keyboard. Only the keyboard's
                    // own region is kept.
                    .ignoresSafeArea(.container, edges: .bottom)
                }
            }
            .task(id: isPresented) {
                guard isPresented else { return }
                try? await Task.sleep(for: .milliseconds(700))
                if !keyboardUp, !closing {
                    withAnimation(.snappy(duration: 0.3)) { standsAlone = true }
                }
            }
    }

    /// Puts the sheet back behind the keyboard, then hands the keyboard back.
    /// The keyboard is resigned rather than left to vanish with the field: a
    /// responder that disappears instead of resigning can leave the
    /// keyboard's safe-area inset behind (see the pill in `ContentView`).
    private func close() {
        guard !closing else { return }
        closing = true
        let resign = {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            DispatchQueue.main.async { finish() }
        }
        if keyboardUp {
            withAnimation(.easeIn(duration: 0.2)) { sunk = true } completion: { resign() }
        } else {
            withAnimation(.snappy(duration: 0.3)) { standsAlone = false } completion: { resign() }
        }
    }

    private func finish() {
        guard closing else { return }
        var quietly = Transaction()
        quietly.disablesAnimations = true
        withTransaction(quietly) {
            isPresented = false
            closing = false
            standsAlone = false
            sunk = false
            sheetHeight = 0
        }
    }

    /// The window's height, to tell how much of it the keyboard has taken,
    /// and its bottom inset, for a sheet standing on the screen's edge.
    private static var window: (height: CGFloat, bottomInset: CGFloat) {
        let key = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        return (key?.bounds.height ?? 0, key?.safeAreaInsets.bottom ?? 0)
    }
}

extension View {
    /// Presents a text-entry prompt: a sheet on the keyboard with the whole
    /// text in view. Deliberately mirrors `.alert(_:isPresented:presenting:)`
    /// — `presenting` hands the subject to the save action rather than having
    /// it read state that dismissal may already have cleared.
    ///
    /// Use this rather than an `.alert` containing a `TextField`; see
    /// `PromptSheet` for why that combination loses edits.
    func prompt<Subject>(
        _ title: String,
        isPresented: Binding<Bool>,
        presenting subject: Subject?,
        message: String? = nil,
        placeholder: String,
        text: Binding<String>,
        multiline: Bool = false,
        saveTitle: String = "Save",
        onSave: @escaping (Subject) -> Void
    ) -> some View {
        modifier(PromptSheetModifier(
            title: title,
            isPresented: isPresented,
            subject: subject,
            message: message,
            placeholder: placeholder,
            text: text,
            multiline: multiline,
            saveTitle: saveTitle,
            onSave: onSave
        ))
    }
}

// MARK: - Number wheel

/// The same card with a wheel in place of the text field, for a prompt whose
/// answer is a count rather than a string.
///
/// A wheel rather than a stepper or a typed number: the useful range is small
/// and every value in it is one flick away, where a stepper makes 12 mean
/// twelve taps and a keypad puts a keyboard over the card to ask for two
/// digits. What a wheel can't do is tell you what you're choosing — "8" is not
/// a thing anyone can picture against their own track names — which is what
/// `preview` is for.
private struct WheelPromptPopup: View {
    let title: String
    let message: String?
    let range: ClosedRange<Int>
    let saveTitle: String
    /// Before and after for one representative subject, recomputed as the
    /// wheel turns. `nil` when there's nothing to show.
    let preview: (Int) -> (before: String, after: String)?
    @Binding var value: Int
    let onSave: (Int) -> Void
    let dismiss: () -> Void

    var body: some View {
        PromptCard(
            title: title,
            message: message,
            saveTitle: saveTitle,
            onSave: { onSave(value); dismiss() },
            dismiss: dismiss
        ) {
            VStack(spacing: 6) {
                Picker(title, selection: $value) {
                    ForEach(Array(range), id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                .labelsHidden()
                .pickerStyle(.wheel)
                // Tall enough to show the neighbours either side — a wheel
                // cropped to one row reads as a stuck text field — and short
                // enough that the card stays a card.
                .frame(height: 110)

                if let preview = preview(value) {
                    // The answer in the user's own words: the first track as
                    // it stands, struck through, over what this count leaves
                    // of it. One line each, because the point is the shape of
                    // the change and not the whole name.
                    VStack(spacing: 2) {
                        Text(preview.before)
                            .strikethrough()
                            .foregroundStyle(.tertiary)
                        Text(preview.after)
                            .foregroundStyle(.secondary)
                    }
                    .font(.uiFootnote)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                    .animation(.none, value: value)
                }
            }
        }
    }
}

private struct WheelPromptModifier: ViewModifier {
    let title: String
    @Binding var isPresented: Bool
    let message: String?
    let range: ClosedRange<Int>
    let saveTitle: String
    let preview: (Int) -> (before: String, after: String)?
    @Binding var value: Int
    let onSave: (Int) -> Void

    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                if isPresented {
                    Color.black.opacity(0.25)
                        .ignoresSafeArea()
                        .onTapGesture {}

                    WheelPromptPopup(
                        title: title,
                        message: message,
                        range: range,
                        saveTitle: saveTitle,
                        preview: preview,
                        value: $value,
                        onSave: onSave,
                        dismiss: { isPresented = false }
                    )
                }
            }
            .animation(.snappy(duration: 0.2), value: isPresented)
        }
    }
}

extension View {
    /// Presents a popup whose answer is a number chosen from a wheel.
    ///
    /// Sibling of `prompt(_:isPresented:presenting:)` and there for the same
    /// reason: it draws its own buttons, so a finger that drags onto one
    /// doesn't fire it. See `PromptSheet`.
    func wheelPrompt(
        _ title: String,
        isPresented: Binding<Bool>,
        message: String? = nil,
        range: ClosedRange<Int>,
        value: Binding<Int>,
        saveTitle: String = "Remove",
        preview: @escaping (Int) -> (before: String, after: String)? = { _ in nil },
        onSave: @escaping (Int) -> Void
    ) -> some View {
        modifier(WheelPromptModifier(
            title: title,
            isPresented: isPresented,
            message: message,
            range: range,
            saveTitle: saveTitle,
            preview: preview,
            value: value,
            onSave: onSave
        ))
    }
}
