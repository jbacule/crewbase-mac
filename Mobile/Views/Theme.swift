import CrewbaseMobileKit
import SwiftUI

/// Crewbase's dark palette, shared with the Mac app's design (PRD 7.20 boards M1–M5).
enum Theme {
    static let bg = Color(hex: "#0B0C0E")
    static let panel = Color(hex: "#14171A")
    static let card = Color(hex: "#1C2025")
    static let raised = Color(hex: "#22272D")
    static let line = Color(hex: "#262B31")
    static let border = Color(hex: "#323840")
    static let text = Color(hex: "#E8EAED")
    static let soft = Color(hex: "#C9CED4")
    static let muted = Color(hex: "#9AA3AD")
    static let faint = Color(hex: "#7D8590")
    static let accent = Color(hex: "#2DD4BF")
    static let accentText = Color(hex: "#5EEAD4")
    static let onAccent = Color(hex: "#052E2A")
    static let userBubble = Color(hex: "#1F3B37")
    static let userBorder = Color(hex: "#2A5A53")
    static let working = Color(hex: "#FBBF24")
    static let success = Color(hex: "#34D399")
    static let error = Color(hex: "#F87171")
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        if s.count == 6 { value = value << 8 | 0xFF }
        self.init(.sRGB, red: Double((value >> 24) & 0xFF) / 255, green: Double((value >> 16) & 0xFF) / 255,
                  blue: Double((value >> 8) & 0xFF) / 255, opacity: Double(value & 0xFF) / 255)
    }
}

/// An agent, space or channel member as a letter tile: the name's first letter on its tinted color.
struct LetterTile: View {
    let name: String
    let color: String
    var size: CGFloat = 44

    var body: some View {
        let tint = Color(hex: color)
        Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
            .font(.system(size: size * 0.36, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).stroke(tint.opacity(0.3), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// A channel: its first two members' tiles, the second smaller and overlapping.
struct ChannelTile: View {
    let members: [MAgent]
    var size: CGFloat = 44

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let first = members.first {
                LetterTile(name: first.name, color: first.color, size: size * 0.78)
            } else {
                LetterTile(name: "#", color: "#60A5FA", size: size * 0.78)
            }
            if members.count > 1 {
                LetterTile(name: members[1].name, color: members[1].color, size: size * 0.56)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: size * 0.17, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: size * 0.17, style: .continuous).stroke(Theme.bg, lineWidth: 2))
                    .offset(x: size * 0.44, y: size * 0.44)
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

struct StatusDot: View {
    var color: Color
    var size: CGFloat = 8
    var body: some View { Circle().fill(color).frame(width: size, height: size) }
}

/// "Jo’s MacBook" with a green dot when connected.
struct MacPill: View {
    @Environment(MobileStore.self) private var store

    var body: some View {
        let online = store.macOnline
        HStack(spacing: 6) {
            StatusDot(color: online ? Theme.success : Theme.faint, size: 6)
            Text(online ? store.macName : String(localized: "\(store.macName) · Offline")).lineLimit(1)
            if online, store.link == .lan {
                Image(systemName: "wifi").font(.system(size: 10, weight: .semibold))
                    .accessibilityLabel(String(localized: "Same network"))
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(online ? Theme.success : Theme.muted)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background((online ? Theme.success.opacity(0.12) : Theme.card), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Theme.onAccent)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Theme.raised.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border))
    }
}

extension MAgentStatus {
    var label: String? {
        switch self {
        case .idle: nil
        case .working: String(localized: "Working…")
        case .needsYou: String(localized: "Needs you")
        }
    }
}

extension Int64 {
    var shortTime: String {
        let date = Date(timeIntervalSince1970: TimeInterval(self) / 1000)
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "Yesterday") }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
