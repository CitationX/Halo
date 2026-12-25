import HaloCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Halo's colour palette. Warm amber on deep night blue, with earthy category colours.
public extension Color {
    /// Accent: buttons, selection, playback controls, the 360° heading wedge.
    static let haloAmber = Color(hex: 0xF5A623)
    /// Deep blue-black behind video.
    static let haloNight = Color(hex: 0x0E1116)
    /// Raised surfaces on dark backgrounds (control bars, cards over video).
    static let haloSlate = Color(hex: 0x1A1F27)
    /// Gear Guard events.
    static let haloEmber = Color(hex: 0xE8572A)
    /// Saved Road Cam clips.
    static let haloForest = Color(hex: 0x4F8A6B)
    /// Incident Cam.
    static let haloSignal = Color(hex: 0xD64545)
    /// Drives.
    static let haloGlacier = Color(hex: 0x5B8DB8)

    /// Text, links and button labels: near-black in light mode (amber text on white is faint, and a
    /// darker amber looks muddy), the brand amber in dark mode. Fills (play button, toggles, Open Drive,
    /// button backgrounds) keep `haloAmber` in both.
    static let haloAccent = Color(light: Color(hex: 0x1D1D1F), dark: Color(hex: 0xF5A623))
    /// A chosen value in a list (Settings, Adjust): gray in light mode like Apple's apps, amber in dark.
    static let haloValue = Color(light: Color(hex: 0x6E6E73), dark: Color(hex: 0xF5A623))

    /// A colour that differs in light and dark mode.
    init(light: Color, dark: Color) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
        })
        #else
        self.init(uiColor: UIColor { traits in traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
        #endif
    }

    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

extension ClipCategory {
    var color: Color {
        switch self {
        case .drive: return .haloGlacier
        case .saved: return .haloForest
        case .gearGuardEvent, .gearGuardOther, .gearGuardStarred: return .haloEmber
        case .gearGuardIncident: return .haloSignal
        case .incident: return .haloSignal
        case .launch: return .haloAmber
        case .export: return .haloGlacier
        case .other: return .gray
        }
    }
}

/// Shown on the welcome screen and in the About box.
public enum HaloText {
    public static let appName = "Halo"
    public static let tagline = "Camera viewer for Rivian Gear Guard & Road Cam"
    public static let disclaimer = "Halo is an independent app and is not affiliated with or endorsed by Rivian."
    /// Set these once the pages are on the website (Docs/AppStore has the text). Hidden while nil.
    public static let privacyPolicyURL: URL? = nil
    public static let supportURL: URL? = nil
}
