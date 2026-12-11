import SwiftUI

enum AppearanceMode: String, CaseIterable {
    case system
    case light
    case dark

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

@Observable
final class ThemeService {
    static let paletteHexes = [
        "DAB894",
        "FFCAAF",
        "F1FFC4",
        "C6E2E9",
        "4D7298",
        "F1E9DB",
        "36413E",
        "56494C",
        "C2D3CD",
        "000000",
        "FFFFFF"
    ]

    /// Old single-color UserDefaults key, kept around purely for one-shot
    /// migration to the per-scheme keys below. Reads on first launch
    /// after the upgrade and seeds both new keys so existing users don't
    /// lose their selection.
    private let legacyHexKey = "selectedAccentHex"
    private let lightHexKey = "selectedAccentHexLight"
    private let darkHexKey = "selectedAccentHexDark"

    /// What the app should actually render as. Everything that sets
    /// `.preferredColorScheme` reads this rather than `appearanceMode`, so
    /// any override lives in exactly one place.
    ///
    /// The app was pinned to dark until 2026-11-12, with the picker hidden;
    /// it came back in Developer settings, still starting on Dark.
    var effectiveColorScheme: ColorScheme? {
        appearanceMode.colorScheme
    }

    /// Not the `"appearanceMode"` the picker wrote before the app was pinned
    /// to dark: a value left there from back then (System, as often as not)
    /// would have come back with the picker, where everyone should start on
    /// Dark.
    private let appearanceModeKey = "appearance"
    /// What a fresh install starts on, per scheme: charcoal reads as ink on
    /// the light background, white as light on the dark one — so the accent
    /// carries the most contrast it can either way, instead of one hue trying
    /// to serve both. Both are members of `paletteHexes`, so anyone who
    /// wanders off can pick their way back.
    ///
    /// Only ever consulted when nothing is stored, so existing users keep
    /// whatever they chose. Static so the migration helper inside `init` can
    /// read them before the instance's stored properties are initialized.
    private static let defaultLightHex = "36413E"
    private static let defaultDarkHex = "FFFFFF"

    private static func defaultHex(for scheme: ColorScheme) -> String {
        scheme == .dark ? defaultDarkHex : defaultLightHex
    }

    /// Accent color the user picked while light mode is the effective
    /// appearance. Persists to UserDefaults on every change.
    var lightHex: String {
        didSet {
            UserDefaults.standard.set(lightHex, forKey: lightHexKey)
        }
    }

    /// Accent color the user picked while dark mode is the effective
    /// appearance. Persists separately from `lightHex`.
    var darkHex: String {
        didSet {
            UserDefaults.standard.set(darkHex, forKey: darkHexKey)
        }
    }

    /// Which color scheme is currently displayed. Updated by the root
    /// view (`ContentView`) whenever SwiftUI's `\.colorScheme`
    /// environment changes — that's the only signal that respects both
    /// the system setting AND any in-app `.preferredColorScheme`
    /// override the user has chosen via Settings.
    ///
    /// The accent-color computed property reads this to decide which
    /// per-scheme hex to return, so every call site that already says
    /// `themeService.accentColor` keeps working unchanged.
    /// Seeded to whatever the app will actually render as, so the very first
    /// frame reads the right per-scheme accent instead of the light one and
    /// then correcting itself.
    /// System guesses dark, the default, until the root view reports.
    var currentScheme: ColorScheme = .dark

    var appearanceMode: AppearanceMode {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: appearanceModeKey)
        }
    }

    /// The hex string for whichever scheme is currently displayed.
    /// Useful for the picker UI ("which swatch is highlighted right
    /// now?") without forcing callers to know which scheme is in
    /// effect.
    var selectedHex: String {
        currentScheme == .dark ? darkHex : lightHex
    }

    var accentColor: Color {
        Color(hex: selectedHex) ?? Color(hex: Self.defaultHex(for: currentScheme)) ?? .blue
    }

    init() {
        let storedLight = UserDefaults.standard.string(forKey: lightHexKey)?.uppercased()
        let storedDark = UserDefaults.standard.string(forKey: darkHexKey)?.uppercased()

        // Migration: if neither per-scheme key has ever been written
        // but the legacy single-color key is present, seed both new
        // keys with the legacy value. After this runs once the legacy
        // key is harmless — we never read it again.
        let legacy = UserDefaults.standard.string(forKey: legacyHexKey)?.uppercased()

        func resolve(_ value: String?, or fallback: String) -> String {
            if let value, Self.paletteHexes.contains(value) { return value }
            return fallback
        }

        if storedLight == nil, storedDark == nil,
           let legacy, Self.paletteHexes.contains(legacy) {
            lightHex = legacy
            darkHex = legacy
        } else {
            lightHex = resolve(storedLight, or: Self.defaultLightHex)
            darkHex = resolve(storedDark, or: Self.defaultDarkHex)
        }

        if let modeRaw = UserDefaults.standard.string(forKey: appearanceModeKey),
           let mode = AppearanceMode(rawValue: modeRaw) {
            appearanceMode = mode
        } else {
            appearanceMode = .dark
        }
        if appearanceMode == .light { currentScheme = .light }
    }

    /// Set the accent color for a specific scheme. Callers in the
    /// Settings UI use this directly so the picker can edit one
    /// scheme's color without affecting the other.
    func setAccent(hex: String, for scheme: ColorScheme) {
        let normalized = hex.uppercased()
        guard Self.paletteHexes.contains(normalized) else { return }
        switch scheme {
        case .dark: darkHex = normalized
        default:    lightHex = normalized
        }
    }

    /// Read the stored hex for a specific scheme. Settings UI reads
    /// this to draw the per-row swatch and the highlighted-checkmark
    /// state inside the picker.
    func selectedHex(for scheme: ColorScheme) -> String {
        scheme == .dark ? darkHex : lightHex
    }

    /// Resolve the SwiftUI `Color` for a specific scheme. Used by
    /// per-row swatches in Settings so the user sees both colors at a
    /// glance regardless of which mode is currently active.
    func accentColor(for scheme: ColorScheme) -> Color {
        Color(hex: selectedHex(for: scheme)) ?? Color(hex: Self.defaultHex(for: scheme)) ?? .blue
    }
}

private extension Color {
    init?(hex: String) {
        let raw = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cleaned = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
    }
}
