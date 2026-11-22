import SwiftUI

// MARK: - Buttons

enum CBButtonKind {
    case primary, secondary, ghost, danger
}

enum CBControlSize {
    case regular, small
    var height: CGFloat { self == .regular ? 34 : 30 }
    var padding: CGFloat { self == .regular ? 14 : 11 }
    var font: CGFloat { self == .regular ? 13 : 12 }
}

/// The app's text buttons (DESIGN.md › Components). Never use bezeled system buttons.
struct CBButtonStyle: ButtonStyle {
    var kind: CBButtonKind = .secondary
    var size: CBControlSize = .regular
    /// Ghost "on" state.
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, kind: kind, size: size, selected: selected)
    }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let kind: CBButtonKind
        let size: CBControlSize
        let selected: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: size.font, weight: kind == .primary ? .semibold : .medium))
                .lineLimit(1)
                .padding(.horizontal, size.padding)
                .frame(minHeight: size.height)
                .foregroundStyle(foreground)
                .background(RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous).fill(fill))
                .overlay {
                    if kind != .primary {
                        RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous)
                            .strokeBorder(Theme.lineStrong, lineWidth: 1)
                    }
                }
                .opacity(enabled ? (configuration.isPressed ? 0.9 : 1) : 0.45)
                .cbFocusRing(focused, radius: Theme.fieldRadius)
                .contentShape(Rectangle())
                .onHover { hovering = enabled && $0 }
                .animation(Theme.motion(reduceMotion), value: hovering)
                .focusEffectDisabled()
        }

        private var foreground: Color {
            switch kind {
            case .primary: Theme.accentInk
            case .danger: Theme.error
            default: Theme.text
            }
        }

        private var fill: Color {
            switch kind {
            case .primary: hovering ? Theme.accentHover : Theme.accent
            case .secondary: hovering ? Theme.hoverFill : Theme.cardRaised
            case .ghost, .danger: selected || hovering ? Theme.cardRaised : .clear
            }
        }
    }
}

/// 32×32 icon button. Callers must give it an accessibility label.
struct CBIconButtonStyle: ButtonStyle {
    var size: CGFloat = 32
    var on = false
    var bordered = false

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, size: size, on: on, bordered: bordered)
    }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let on: Bool
        let bordered: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 14))
                .foregroundStyle(hovering || on ? Theme.text : Theme.muted)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous)
                    .fill(hovering || on ? Theme.cardRaised : .clear))
                .overlay {
                    if bordered {
                        RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous).strokeBorder(Theme.line)
                    }
                }
                .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
                .cbFocusRing(focused, radius: Theme.buttonRadius)
                .contentShape(Rectangle())
                .onHover { hovering = enabled && $0 }
                .focusEffectDisabled()
        }
    }
}

extension View {
    /// A custom keyboard focus outline (accent, 2pt) for controls that turn the system ring off.
    /// Shows only when the control has keyboard focus (Full Keyboard Access or Tab navigation).
    func cbFocusRing(_ focused: Bool, radius: CGFloat) -> some View {
        overlay {
            if focused {
                RoundedRectangle(cornerRadius: radius + 2, style: .continuous)
                    .strokeBorder(Theme.focusRing, lineWidth: 2)
                    .padding(-3)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// A plain button (no chrome of its own) that still shows the custom focus outline, for rows,
/// rail buttons and menu triggers that draw their own look.
struct CBPlainFocusStyle: ButtonStyle {
    var radius: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, radius: radius)
    }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let radius: CGFloat
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .opacity(configuration.isPressed ? 0.85 : 1)
                .cbFocusRing(focused, radius: radius)
                .focusEffectDisabled()
        }
    }
}

/// Lets a tap-to-select row take keyboard focus (Full Keyboard Access / Tab) and act on Return or
/// Space, with the custom focus outline.
private struct KeyboardActivatable: ViewModifier {
    let radius: CGFloat
    let action: () -> Void
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable(interactions: .activate)
            .focused($focused)
            .focusEffectDisabled()
            .cbFocusRing(focused, radius: radius)
            .onKeyPress(.return) { action(); return .handled }
            .onKeyPress(.space) { action(); return .handled }
    }
}

extension View {
    func cbKeyboardActivatable(radius: CGFloat = 8, action: @escaping () -> Void) -> some View {
        modifier(KeyboardActivatable(radius: radius, action: action))
    }
}

extension ButtonStyle where Self == CBButtonStyle {
    static var cbPrimary: CBButtonStyle { CBButtonStyle(kind: .primary) }
    static var cbSecondary: CBButtonStyle { CBButtonStyle(kind: .secondary) }
    static var cbGhost: CBButtonStyle { CBButtonStyle(kind: .ghost) }
    static var cbDanger: CBButtonStyle { CBButtonStyle(kind: .danger) }
    static func cb(_ kind: CBButtonKind, _ size: CBControlSize = .regular, selected: Bool = false) -> CBButtonStyle {
        CBButtonStyle(kind: kind, size: size, selected: selected)
    }
}

extension ButtonStyle where Self == CBIconButtonStyle {
    static var cbIcon: CBIconButtonStyle { CBIconButtonStyle() }
}

/// A plain link-like text button in accent color.
struct CBLinkButtonStyle: ButtonStyle {
    var color: Color = Theme.accentText

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(color)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
            .focusEffectDisabled()
    }
}

// MARK: - Text fields

/// Field chrome shared by text fields, editors, selects and the search field.
struct CBFieldChrome: ViewModifier {
    var focused: Bool
    var height: CGFloat? = 34
    var border: Color = Theme.lineStrong
    var radius: CGFloat = Theme.fieldRadius

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 11)
            .frame(minHeight: height)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(focused ? Theme.accent : border, lineWidth: 1))
    }
}

/// A text field with the app's look; `secure` hides the text.
struct CBTextField: View {
    let placeholder: String
    @Binding var text: String
    var secure = false
    var monospaced = false
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if secure {
                SecureField("", text: $text, prompt: prompt)
            } else {
                TextField("", text: $text, prompt: prompt)
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 14, design: monospaced ? .monospaced : .default))
        .foregroundStyle(Theme.text)
        .focused($focused)
        .focusEffectDisabled()
        .onSubmit(onSubmit)
        .modifier(CBFieldChrome(focused: focused))
        .accessibilityLabel(placeholder)
    }

    private var prompt: Text { Text(placeholder).foregroundStyle(Theme.faint) }
}

/// Search field: a text field with a leading magnifier, height 34, softer border.
struct CBSearchField: View {
    let placeholder: String
    @Binding var text: String
    var focusToken = 0
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.faint)
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.faint))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .focusEffectDisabled()
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .modifier(CBFieldChrome(focused: focused, border: Theme.line))
        .onChange(of: focusToken) { focused = true }
        .accessibilityLabel(placeholder)
    }
}

// MARK: - Toggle

/// Track 38×22 (off line-strong, on accent) with a 16 pt white knob. Draws only the switch: the row
/// around it shows the title, so give the Toggle an accessibility label.
struct CBToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration)
    }

    private struct Styled: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            HStack(spacing: 12) {
                Button {
                    withAnimation(Theme.motion(reduceMotion)) { configuration.isOn.toggle() }
                } label: {
                    ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                        Capsule().fill(configuration.isOn ? Theme.accent : Theme.lineStrong)
                        Circle().fill(.white).frame(width: 16, height: 16).padding(3)
                            .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                    }
                    .frame(width: 38, height: 22)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .opacity(enabled ? 1 : 0.45)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(configuration.isOn ? "On" : "Off")
        }
    }
}

/// A square check for lists of options.
struct CBCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(configuration.isOn ? Theme.accentInk : .clear)
                    .frame(width: 16, height: 16)
                    .background(RoundedRectangle(cornerRadius: 4).fill(configuration.isOn ? Theme.accent : Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(configuration.isOn ? Theme.accent : Theme.lineStrong))
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

extension ToggleStyle where Self == CBToggleStyle {
    static var cb: CBToggleStyle { CBToggleStyle() }
}

extension ToggleStyle where Self == CBCheckboxStyle {
    static var cbCheckbox: CBCheckboxStyle { CBCheckboxStyle() }
}

// MARK: - Segmented control

struct CBSegmented<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    /// Tighter segments for narrow panels (the inspector).
    var compact = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let active = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.label)
                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Theme.text : Theme.muted)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, compact ? 9 : 12)
                        .frame(height: compact ? 24 : 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(active ? Theme.cardRaised : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous).strokeBorder(Theme.line))
    }
}

// MARK: - Cards, rows, labels, chips, badges, dots

struct CBCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.line))
    }
}

/// A row inside a card: title, optional subtitle, trailing control. Use `CBDivider` between rows.
struct CBSettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
    }
}

extension CBSettingsRow where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

struct CBDivider: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1) }
}

struct CBSectionLabel: View {
    let text: String
    var narrow = false
    init(_ text: String, narrow: Bool = false) {
        self.text = text
        self.narrow = narrow
    }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: narrow ? 11.5 : 12, weight: .semibold))
            .tracking((narrow ? 11.5 : 12) * 0.06)
            .foregroundStyle(narrow ? Theme.groupLabel : Theme.muted)
            .accessibilityAddTraits(.isHeader)
    }
}

struct CBChip<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 5, content: content)
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.cardRaised))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.lineStrong))
    }
}

struct CBBadge: View {
    enum Tone { case success, neutral, accent, error }
    let text: String
    var tone: Tone = .neutral

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill))
            .foregroundStyle(foreground)
    }

    private var fill: Color {
        switch tone {
        case .success: Theme.success.opacity(0.15)
        case .accent: Theme.accent.opacity(0.15)
        case .error: Theme.error.opacity(0.13)
        case .neutral: Theme.cardRaised
        }
    }

    private var foreground: Color {
        switch tone {
        case .success: Theme.success
        case .accent: Theme.accentText
        case .error: Theme.error
        case .neutral: Theme.muted
        }
    }
}

struct CBStatusDot: View {
    enum Status { case done, working, waiting, error, idle }
    let status: Status
    var size: CGFloat = 9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .opacity(status == .working && pulse ? 0.45 : 1)
            .onAppear {
                guard status == .working, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
            }
    }

    private var color: Color {
        switch status {
        case .done: Theme.accent
        case .working: Theme.working
        case .waiting: Theme.waiting
        case .error: Theme.error
        case .idle: Theme.idle
        }
    }
}

// MARK: - Text editor

/// Multi-line text field: the text field look, min height 40, grows with content up to `maxHeight`.
struct CBTextEditor: View {
    let placeholder: String
    @Binding var text: String
    var minHeight: CGFloat = 40
    var maxHeight: CGFloat = 220
    var monospaced = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.faint)
                    .padding(.top, 8)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $text)
                .font(.system(size: 13, design: monospaced ? .monospaced : .default))
                .foregroundStyle(Theme.text)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .focused($focused)
                .focusEffectDisabled()
                .padding(.vertical, 7)
                .padding(.horizontal, -5)
        }
        .frame(minHeight: minHeight, maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(CBFieldChrome(focused: focused, height: nil))
        .accessibilityLabel(placeholder)
    }
}

/// A small label above a field, used in narrow panels.
struct CBFieldLabel<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.muted)
            content()
        }
    }
}

/// Eight color swatches as a radio group.
struct CBSwatchPicker: View {
    @Binding var selection: String
    var colors: [String]
    var size: CGFloat = 18

    var body: some View {
        HStack(spacing: 7) {
            ForEach(colors, id: \.self) { hex in
                let on = hex.lowercased() == selection.lowercased()
                Button {
                    selection = hex
                } label: {
                    Circle()
                        .fill(Color(hexString: hex))
                        .frame(width: size, height: size)
                        .overlay(Circle().strokeBorder(Theme.text, lineWidth: on ? 2 : 0).padding(-3))
                        .padding(3)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel("Color \(hex)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Color")
    }
}

// MARK: - Slider

/// A 4 pt track (line-strong, accent fill up to the value) with a 14 pt white knob. Drag or click to
/// set; arrow keys and VoiceOver adjust by `step`. No system slider chrome.
struct CBSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.05
    var width: CGFloat?
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { proxy in
            let fraction = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
            let knob: CGFloat = 14
            let travel = max(proxy.size.width - knob, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.lineStrong).frame(height: 4)
                Capsule().fill(Theme.accent).frame(width: knob / 2 + travel * fraction, height: 4)
                Circle().fill(.white).frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                    .overlay(Circle().strokeBorder(Theme.focusRing, lineWidth: focused ? 2 : 0).padding(-3))
                    .offset(x: travel * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard enabled else { return }
                let f = min(max((drag.location.x - knob / 2) / travel, 0), 1)
                set(range.lowerBound + Double(f) * (range.upperBound - range.lowerBound))
            })
        }
        .frame(width: width, height: 22)
        .opacity(enabled ? 1 : 0.45)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { set(value - step); return .handled }
        .onKeyPress(.rightArrow) { set(value + step); return .handled }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(value + step)
            case .decrement: set(value - step)
            @unknown default: break
            }
        }
    }

    private func set(_ raw: Double) {
        let stepped = (raw / step).rounded() * step
        let next = min(max(stepped, range.lowerBound), range.upperBound)
        if abs(next - value) > 0.0001 { value = next }
    }
}
