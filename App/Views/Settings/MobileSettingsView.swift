import AppKit
import Combine
import CoreImage.CIFilterBuiltins
import CrewbaseCore
import CrewbaseMobileKit
import SwiftUI

/// Settings › This Computer › Mobile (PRD 7.20): pair an iPhone or iPad, see paired devices and the relay.
struct MobileSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var relayDraft = ""
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        let mobile = model.mobile
        SettingsPage(title: String(localized: "Mobile"),
                     subtitle: String(localized: "Use Crewbase on your iPhone or iPad, at home or away. Your Mac does the work.")) {
            if let prompt = mobile.pairPrompt {
                pairPrompt(prompt)
            }
            pairCard(mobile)
            if let error = mobile.pairError {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
            }

            CBSectionLabel(String(localized: "Paired Devices")).padding(.top, 4)
            CBCard {
                if mobile.devices.isEmpty {
                    CBSettingsRow(title: String(localized: "No Devices Yet"),
                                  subtitle: String(localized: "Paired phones and iPads show here."))
                } else {
                    ForEach(Array(mobile.devices.enumerated()), id: \.element.id) { index, device in
                        if index > 0 { CBDivider() }
                        CBSettingsRow(title: device.name, subtitle: deviceSubtitle(device, online: mobile.online.contains(device.id))) {
                            Button(String(localized: "Remove")) { model.mobileBridge?.removeDevice(device.id) }
                                .buttonStyle(.cb(.secondary, .small))
                                .accessibilityLabel(String(localized: "Remove \(device.name)"))
                        }
                    }
                }
            }

            CBSectionLabel(String(localized: "Connection")).padding(.top, 4)
            CBCard {
                CBSettingsRow(title: String(localized: "Relay"), subtitle: relaySubtitle(mobile.relay)) {
                    CBBadge(text: relayBadge(mobile.relay).0, tone: relayBadge(mobile.relay).1)
                }
                CBDivider()
                HStack(spacing: 8) {
                    CBTextField(placeholder: "https://crewbase-relay.example.workers.dev", text: $relayDraft, monospaced: true,
                                onSubmit: saveRelay)
                    Button(String(localized: "Save")) { saveRelay() }
                        .buttonStyle(.cb(.secondary, .small))
                        .disabled(relayDraft.trimmingCharacters(in: .whitespaces) == mobile.settings.relayURL)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                CBDivider()
                CBSettingsRow(title: String(localized: "Connect Directly on the Same Wi‑Fi"),
                              subtitle: mobile.settings.lanEnabled
                                  ? (mobile.lanAdvertising ? String(localized: "Phones on this network connect straight to this Mac.")
                                                           : String(localized: "Starting…"))
                                  : String(localized: "Phones always go through the relay.")) {
                    Toggle(String(localized: "Connect Directly on the Same Wi‑Fi"),
                           isOn: Binding(get: { mobile.settings.lanEnabled },
                                         set: { value in model.mobileBridge?.updateSettings { $0.lanEnabled = value } }))
                        .toggleStyle(.cb).labelsHidden()
                }
            }
            Text("The relay runs on your own Cloudflare account and only passes encrypted messages. It can’t read your chats.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
        .onAppear { relayDraft = model.mobile.settings.relayURL }
        .onReceive(tick) { now = $0 }
    }

    // MARK: Pairing

    @ViewBuilder
    private func pairCard(_ mobile: MobileUIState) -> some View {
        CBCard {
            HStack(alignment: .center, spacing: 18) {
                Group {
                    if let offer = mobile.offer, remaining(offer) > 0, let image = Self.qrImage(offer.url.absoluteString) {
                        Image(nsImage: image).interpolation(.none).resizable()
                            .frame(width: 150, height: 150)
                            .padding(8).background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel(String(localized: "Pairing QR code"))
                    } else {
                        RoundedRectangle(cornerRadius: 10).fill(Theme.line.opacity(0.4))
                            .frame(width: 166, height: 166)
                            .overlay(Image(systemName: "qrcode").font(.system(size: 40)).foregroundStyle(Theme.muted))
                            .accessibilityHidden(true)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Pair iPhone or iPad").font(.system(size: 15, weight: .semibold))
                    if mobile.settings.relayURL.isEmpty {
                        Text("Add your relay URL below first. Then make a code here and scan it with Crewbase on your phone.")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Open Crewbase on your phone and scan this code. It works once and expires in 5 minutes.")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    if let offer = mobile.offer, remaining(offer) > 0 {
                        Text("Expires in \(Self.clock(remaining(offer)))").font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Theme.muted)
                        HStack(spacing: 8) {
                            Button(String(localized: "New Code")) { model.mobileBridge?.newPairingOffer() }
                                .buttonStyle(.cb(.secondary, .small))
                            Button(String(localized: "Copy Link")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(offer.url.absoluteString, forType: .string)
                            }
                            .buttonStyle(.cb(.ghost, .small))
                            .help(String(localized: "For the iOS Simulator, which has no camera."))
                        }
                    } else {
                        Button(String(localized: "Show Pairing Code")) { model.mobileBridge?.newPairingOffer() }
                            .buttonStyle(.cb(.primary, .small))
                            .disabled(mobile.settings.relayURL.isEmpty)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
        }
    }

    private func pairPrompt(_ prompt: MobilePairPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Allow “\(prompt.name)”?").font(.system(size: 14, weight: .semibold))
            Text("It will see your spaces, agents, channels and chats, send messages and answer Allow cards. It can’t see the vault or change Mac settings.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button(String(localized: "Don’t Allow")) { model.mobileBridge?.answerPairPrompt(allow: false) }
                    .buttonStyle(.cb(.secondary, .small))
                Button(String(localized: "Allow")) { model.mobileBridge?.answerPairPrompt(allow: true) }
                    .buttonStyle(.cb(.primary, .small))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.accent, lineWidth: 1))
    }

    private func saveRelay() {
        let value = relayDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        model.mobileBridge?.updateSettings { $0.relayURL = value }
        model.mobile.offer = nil
    }

    private func remaining(_ offer: PairingOffer) -> Int {
        max(0, Int((Double(offer.exp) / 1000 - now.timeIntervalSince1970).rounded(.up)))
    }

    static func clock(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }

    private func deviceSubtitle(_ device: MobileDevice, online: Bool) -> String {
        let kind = device.isPad ? "iPad" : "iPhone"
        if online { return String(localized: "\(kind) · Connected now") }
        guard let seen = device.lastSeen else { return kind }
        let date = Date(timeIntervalSince1970: TimeInterval(seen) / 1000)
        return String(localized: "\(kind) · Last seen \(date.formatted(.relative(presentation: .named)))")
    }

    private func relaySubtitle(_ status: RelayStatus) -> String {
        switch status {
        case .off: String(localized: "Add the URL of the relay you deployed from relay/ in the Crewbase repo.")
        case .connecting: String(localized: "Connecting…")
        case .connected: String(localized: "Phones can reach this Mac from anywhere.")
        case .failed(let message): message
        }
    }

    private func relayBadge(_ status: RelayStatus) -> (String, CBBadge.Tone) {
        switch status {
        case .off: (String(localized: "Off"), .neutral)
        case .connecting: (String(localized: "Connecting"), .neutral)
        case .connected: (String(localized: "Connected"), .success)
        case .failed: (String(localized: "Not Connected"), .error)
        }
    }

    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
