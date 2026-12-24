import HaloCore
import SwiftUI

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
