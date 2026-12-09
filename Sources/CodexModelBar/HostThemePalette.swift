import AppKit
import CodexModelBarCore

/// Grounded, macOS-native visual tokens mapped per host app and Light/Dark polarity.
enum HostThemePalette {
    static func appearance(for profile: HostThemeProfile) -> NSAppearance? {
        NSAppearance(named: profile.mode == .dark ? .darkAqua : .aqua)
    }

    static func barMaterial(for profile: HostThemeProfile) -> NSVisualEffectView.Material {
        profile.mode == .dark ? .hudWindow : .menu
    }

    static func popoverMaterial(for profile: HostThemeProfile) -> NSVisualEffectView.Material {
        .popover
    }

    /// Accent color harmonizing cleanly with each AI desktop host while preserving crisp legibility.
    static func accentColor(for profile: HostThemeProfile) -> NSColor {
        switch profile.host {
        case .claudeDesktop:
            // Warm Claude terracotta-copper accent grounded in Claude Desktop's UI.
            return profile.mode == .dark
                ? NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1.0) // #D97757
                : NSColor(srgbRed: 0.79, green: 0.39, blue: 0.26, alpha: 1.0) // #C96442
        case .zcode:
            // Z.ai violet accent for zCode's dark/light chrome.
            return profile.mode == .dark
                ? NSColor(srgbRed: 0.62, green: 0.55, blue: 1.00, alpha: 1.0) // #9E8CFF
                : NSColor(srgbRed: 0.40, green: 0.30, blue: 0.88, alpha: 1.0) // #664DE0
        case .antigravityIDE, .antigravity:
            // Crisp Gemini sapphire accent tailored to Antigravity IDE's Dark Modern / Light chrome.
            return profile.mode == .dark
                ? NSColor(srgbRed: 0.36, green: 0.61, blue: 1.00, alpha: 1.0) // #5B9BFF
                : NSColor(srgbRed: 0.15, green: 0.39, blue: 0.92, alpha: 1.0) // #2563EB
        case .codex:
            return .controlAccentColor
        }
    }

    /// Subtle translucent tint harmonized with the host window's background surface hex.
    static func surfaceOverlayColor(for profile: HostThemeProfile) -> NSColor {
        if let hex = profile.surfaceHex, let rgb = HostThemeResolver.rgbComponents(hex: hex) {
            let alpha: CGFloat = profile.mode == .dark ? 0.80 : 0.72
            return NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: alpha)
        }
        return profile.mode == .dark
            ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.13, alpha: 0.82)
            : NSColor(white: 1.0, alpha: 0.72)
    }

    static func borderColor(for profile: HostThemeProfile) -> NSColor {
        profile.mode == .dark
            ? NSColor(white: 1.0, alpha: 0.14)
            : NSColor(white: 0.0, alpha: 0.13)
    }

    static func inactiveActionFill(for profile: HostThemeProfile, hovering: Bool) -> NSColor {
        if hovering {
            return accentColor(for: profile).withAlphaComponent(profile.mode == .dark ? 0.24 : 0.16)
        }
        return profile.mode == .dark
            ? NSColor(white: 1.0, alpha: 0.085)
            : NSColor(white: 0.0, alpha: 0.055)
    }

    static func modelHoverFill(for profile: HostThemeProfile) -> NSColor {
        profile.mode == .dark
            ? NSColor(white: 1.0, alpha: 0.13)
            : NSColor(white: 0.0, alpha: 0.085)
    }

    static func primaryLabelColor(for profile: HostThemeProfile) -> NSColor {
        profile.mode == .dark
            ? NSColor(srgbRed: 0.94, green: 0.94, blue: 0.96, alpha: 1.0)
            : NSColor(srgbRed: 0.10, green: 0.10, blue: 0.12, alpha: 1.0)
    }

    static func secondaryLabelColor(for profile: HostThemeProfile) -> NSColor {
        profile.mode == .dark
            ? NSColor(white: 1.0, alpha: 0.68)
            : NSColor(white: 0.0, alpha: 0.62)
    }

    static func tertiaryLabelColor(for profile: HostThemeProfile) -> NSColor {
        profile.mode == .dark
            ? NSColor(white: 1.0, alpha: 0.45)
            : NSColor(white: 0.0, alpha: 0.45)
    }

    static func editorBackgroundColor(for profile: HostThemeProfile) -> NSColor {
        profile.mode == .dark
            ? NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 0.94)
            : NSColor(white: 1.0, alpha: 0.92)
    }

    static func hostBadgeFill(for profile: HostThemeProfile) -> NSColor {
        profile.mode == .dark
            ? NSColor(white: 1.0, alpha: 0.10)
            : NSColor(white: 0.0, alpha: 0.075)
    }
}
