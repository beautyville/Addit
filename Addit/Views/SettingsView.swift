import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    /// Same defaults key the library's layout menu writes, so the two stay in
    /// lockstep with no plumbing. Icons is the default for a fresh install.
    @AppStorage(LibraryLayout.storageKey) private var layout: LibraryLayout = .grid

    var body: some View {
        NavigationStack {
            Form {
                Section("Library") {
                    Picker("Layout", selection: $layout) {
                        ForEach(LibraryLayout.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    legalLink("Terms of Use", url: Constants.termsOfUseURL)
                    legalLink("Privacy Policy", url: Constants.privacyPolicyURL)
                } header: {
                    Text("Legal")
                } footer: {
                    // The short version, readable with no network. The pages
                    // themselves are the agreement; this is the sentence a
                    // user should not have to open a browser to find.
                    Text("Addit plays music from your own cloud storage and hosts nothing itself. You are responsible for holding the rights to what you add, play and share. Who can open a shared album is decided by your cloud provider's permissions, not by Addit.")
                }

                Section {
                    NavigationLink("Developer") {
                        // The pushed screen's own `dismiss` would only pop it;
                        // the replays need the whole sheet gone.
                        DeveloperSettingsView(closeSettings: { dismiss() })
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }

    /// A row that leaves the app. Marked with the standard outward arrow
    /// rather than a disclosure chevron, which would promise a push.
    private func legalLink(_ title: String, url: URL) -> some View {
        Link(destination: url) {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.uiFootnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
    }
}

/// Appearance and the default colour, and the tools for looking at parts of
/// the app again. In every build, since the colours are here (2026-11-12, at
/// the user's ask); the tools are debug builds only, as they always were.
private struct DeveloperSettingsView: View {
    /// Dismisses Settings itself, not just this screen.
    let closeSettings: () -> Void

    @Environment(ThemeService.self) private var themeService
    /// Which scheme's accent the picker sheet is currently editing.
    /// `nil` = sheet closed. Driving presentation off this optional
    /// (instead of a separate `Bool`) means the sheet always knows
    /// which scheme to operate on without an extra prop drill.
    @State private var editingScheme: ColorScheme? = nil
    #if DEBUG
    /// Debug only, so the once-ever intro can be looked at more than once
    /// while its copy is still being written.
    @AppStorage(AppStorageKey.hasSeenWelcomeIntro) private var hasSeenWelcomeIntro = false
    /// The sign-in screen over the library, sessions untouched. It needs no
    /// way back from here: every exit from that screen ends it, and "just use
    /// local" is always one of them (`SignInView`).
    @AppStorage(AppStorageKey.replaysSignIn) private var replaysSignIn = false
    #endif
    @AppStorage(AppStorageKey.libraryLabelEffect) private var labelEffect: LibraryLabelEffect = .recall

    var body: some View {
        Form {
            // Dark by default (`ThemeService`). Light is the app's reserve
            // mode and hasn't been looked over since it was pinned to dark.
            Section {
                Picker("Appearance", selection: Binding(
                    get: { themeService.appearanceMode },
                    set: { themeService.appearanceMode = $0 }
                )) {
                    ForEach(AppearanceMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            // Per-scheme accent rows. Each shows its own swatch so
            // the user sees both colors at a glance even while
            // viewing in a single mode. Tapping either opens the
            // same picker sheet, scoped to that scheme.
            Section("Default Color") {
                accentRow(label: "Light Mode", scheme: .light)
                accentRow(label: "Dark Mode", scheme: .dark)
            }

            // Which way the grid's titles go with the scroll, for trying the
            // two side by side. Switching starts the grid over at the top.
            Section {
                Picker("Labels", selection: $labelEffect) {
                    ForEach(LibraryLabelEffect.allCases) { effect in
                        Text(effect.title).tag(effect)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Library Scroll")
            } footer: {
                Text(labelEffect.summary)
            }

            #if DEBUG
            Section("Tools") {
                NavigationLink("Cache Inspector") {
                    CacheInspectorView()
                }
                Button("Replay Welcome Intro") {
                    hasSeenWelcomeIntro = false
                    closeSettings()
                }
                .disabled(!hasSeenWelcomeIntro)
                Button("Replay Sign-In") {
                    closeSettings()
                    replaysSignIn = true
                }
            }
            #endif
        }
        .navigationTitle("Developer")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: Binding(
            get: { editingScheme.map(SchemeIdentifier.init) },
            set: { editingScheme = $0?.scheme }
        )) { identifier in
            AccentColorPickerSheet(scheme: identifier.scheme)
                .scrollIndicators(.hidden)
        }
    }

    private func accentRow(label: String, scheme: ColorScheme) -> some View {
        Button {
            editingScheme = scheme
        } label: {
            HStack {
                Text(label)
                Spacer()
                RoundedRectangle(cornerRadius: 6)
                    .fill(themeService.accentColor(for: scheme))
                    .frame(width: 22, height: 22)
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.primary.opacity(0.2), lineWidth: 1)
                    }
            }
        }
        .buttonStyle(.plain)
    }
}

/// Identifiable wrapper so `ColorScheme` (which isn't `Identifiable` by
/// default) can drive `.sheet(item:)`. Lets us bind sheet presentation
/// directly to "which scheme are we editing right now."
private struct SchemeIdentifier: Identifiable {
    let scheme: ColorScheme
    var id: String { scheme == .dark ? "dark" : "light" }
}

private struct AccentColorPickerSheet: View {
    /// Which scheme this picker is editing. The sheet operates on a
    /// single scheme at a time so the user can pick distinct colors
    /// for light and dark.
    let scheme: ColorScheme

    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeService.self) private var themeService

    private let columns = [GridItem(.adaptive(minimum: 62), spacing: 14)]

    private var navTitle: String {
        scheme == .dark ? "Dark Mode Color" : "Light Mode Color"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(ThemeService.paletteHexes, id: \.self) { hex in
                        let isSelected = themeService.selectedHex(for: scheme) == hex
                        Button {
                            themeService.setAccent(hex: hex, for: scheme)
                        } label: {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(themeColor(hex))
                                .frame(height: 62)
                                .overlay(alignment: .topTrailing) {
                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.white, .black.opacity(0.35))
                                            .padding(6)
                                    }
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(isSelected ? Color.primary : Color.primary.opacity(0.2), lineWidth: isSelected ? 2 : 1)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Color \(hex)")
                    }
                }
                .padding()
            }
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func themeColor(_ hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let value = UInt64(cleaned, radix: 16) else { return .clear }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        return Color(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
    }
}
