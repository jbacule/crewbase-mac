import AppKit
import SwiftUI

/// Color tokens from docs/DESIGN.md. Dark values come from the design; light values are neutral
/// counterparts with the same accent.
enum Theme {
    // Surfaces (dark is the reference; light uses neutral surfaces with the same accent).
    static let ground = Color.dynamic(dark: 0x0E1012, light: 0xF7F7F6)
    static let rail = Color.dynamic(dark: 0x0A0B0D, light: 0xEDEDEB)
    static let pane = Color.dynamic(dark: 0x14171A, light: 0xFBFBFA)
    static let card = Color.dynamic(dark: 0x1C2025, light: 0xFFFFFF)
    static let cardRaised = Color.dynamic(dark: 0x22272D, light: 0xF0F0EE)
    static let hoverFill = Color.dynamic(dark: 0x2A3037, light: 0xE8E8E5)
    /// Menus, popovers, sheets.
    static let panel = Color.dynamic(dark: 0x181B1F, light: 0xFFFFFF)
    static let line = Color.dynamic(dark: 0x262B31, light: 0xE4E4E1)
    static let lineStrong = Color.dynamic(dark: 0x323840, light: 0xD3D3CF)
    static let text = Color.dynamic(dark: 0xE8EAED, light: 0x1F2328)
    static let muted = Color.dynamic(dark: 0x9AA3AD, light: 0x5E6670)
    static let faint = Color.dynamic(dark: 0x7D8590, light: 0x7D8590)
    /// Group labels inside narrow panels and menus.
    static let groupLabel = Color.dynamic(dark: 0x5D656E, light: 0x8A9098)
    static let idle = Color.dynamic(dark: 0x3A424B, light: 0xC5C8CC)
    static let accent = Color(hex: 0x2DD4BF)
    static let accentHover = Color(hex: 0x5EEAD4)
    static let accentInk = Color(hex: 0x052E2A)
    static let accentText = Color.dynamic(dark: 0x2DD4BF, light: 0x0F8F80)
    static let userBubble = Color.dynamic(dark: 0x1F3B37, light: 0xD9F4EF)
    static let userBubbleBorder = Color.dynamic(dark: 0x2B524C, light: 0xA9E3D8)
    static let working = Color(hex: 0xFBBF24)
    static let waiting = Color(hex: 0xFB923C)
    static let error = Color.dynamic(dark: 0xF87171, light: 0xDC2626)
    static let success = Color(hex: 0x34D399)
    static let stopFill = Color.dynamic(dark: 0xE8EAED, light: 0x1F2328)
    static let stopInk = Color.dynamic(dark: 0x0E1012, light: 0xFFFFFF)

    static let railWidth: CGFloat = 60
    static let listWidth: CGFloat = 280
    static let cardRadius: CGFloat = 12
    static let fieldRadius: CGFloat = 9
    static let menuRadius: CGFloat = 11
    static let sheetRadius: CGFloat = 16
    static let bubbleRadius: CGFloat = 16
    static let bubbleTailRadius: CGFloat = 5
    static let buttonRadius: CGFloat = 8

    /// 150 ms ease for hover and toggles; none with Reduce Motion.
    static func motion(_ reduce: Bool) -> Animation? { reduce ? nil : .easeOut(duration: 0.15) }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }

    /// Parses "#RRGGBB"; falls back to the accent.
    init(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        self.init(hex: UInt32(cleaned, radix: 16) ?? 0x2DD4BF)
    }

    static func dynamic(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

enum RelativeTime {
    static func string(fromMillis ms: Int64, now: Date = Date()) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let seconds = now.timeIntervalSince(date)
        if seconds < 45 { return String(localized: "now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }

    static func duration(ms: Int64) -> String {
        let s = Double(ms) / 1000
        if s < 60 { return s < 10 ? String(format: "%.1fs", s) : "\(Int(s.rounded()))s" }
        return "\(Int(s) / 60)m \(Int(s) % 60)s"
    }
}
