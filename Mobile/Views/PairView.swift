@preconcurrency import AVFoundation
import CrewbaseMobileKit
import SwiftUI

/// First launch (board M1): "Connect to Your Mac". Scan the Mac's QR code, or paste its link.
struct PairView: View {
    @Environment(MobileStore.self) private var store
    @State private var pasting = false
    @State private var link = ""
    @State private var cameraAllowed = AVCaptureDevice.authorizationStatus(for: .video) != .denied
    @State private var scanned = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text("C").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.accent)
                    .frame(width: 36, height: 36).background(Theme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                Text("Crewbase").font(.system(size: 15, weight: .semibold))
            }
            Text("Connect to Your Mac").font(.system(size: 28, weight: .bold))
            Text("On your Mac, open Crewbase › Settings › Mobile and scan the code.")
                .font(.system(size: 15)).foregroundStyle(Theme.muted)

            ZStack {
                RoundedRectangle(cornerRadius: 22).fill(Theme.panel)
                    .overlay(RoundedRectangle(cornerRadius: 22).stroke(Theme.line))
                if store.pairingState == .waiting {
                    VStack(spacing: 12) {
                        ProgressView().tint(Theme.accent)
                        Text("Waiting for your Mac to allow this device…").font(.system(size: 14)).foregroundStyle(Theme.soft)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                } else if cameraAllowed, ScannerView.isAvailable {
                    ScannerView { value in
                        guard !scanned, let offer = PairingOffer(string: value) else { return }
                        scanned = true
                        store.pair(with: offer)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                    ScanCorners().frame(width: 210, height: 210).allowsHitTesting(false)
                    VStack {
                        Spacer()
                        Text("Point the camera at the code").font(.system(size: 13)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 4).background(.black.opacity(0.4), in: Capsule())
                            .padding(.bottom, 16)
                    }
                } else {
                    VStack(spacing: 10) {
                        ScanCorners().frame(width: 160, height: 160)
                        Text(ScannerView.isAvailable ? String(localized: "Allow camera access in Settings to scan, or paste the link from your Mac.")
                                                     : String(localized: "No camera here. Paste the link from your Mac instead."))
                            .font(.system(size: 13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            if case .failed(let message) = store.pairingState {
                Text(message).font(.system(size: 13)).foregroundStyle(Theme.error)
                Button(String(localized: "Try Again")) {
                    scanned = false
                    store.pairingState = .idle
                }
                .buttonStyle(SecondaryButtonStyle())
            }

            Button(String(localized: "Paste Link Instead")) { pasting = true }
                .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.accentText)
                .frame(maxWidth: .infinity)

            Label(String(localized: "End-to-end encrypted. The relay can’t read your chats."), systemImage: "lock")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 22)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .alert(String(localized: "Paste Link"), isPresented: $pasting) {
            TextField(PairingOffer.appScheme + "://pair?d=…", text: $link)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button(String(localized: "Connect")) {
                if let offer = PairingOffer(string: link) {
                    store.pair(with: offer)
                } else {
                    store.pairingState = .failed(String(localized: "That isn't a Crewbase pairing link."))
                }
                link = ""
            }
            Button(String(localized: "Cancel"), role: .cancel) { link = "" }
        } message: {
            Text("On your Mac, click Copy Link under the code.")
        }
        .task {
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                cameraAllowed = await AVCaptureDevice.requestAccess(for: .video)
            }
        }
    }
}

struct ScanCorners: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            let l = s * 0.21
            Path { p in
                p.move(to: CGPoint(x: 0, y: l)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: l, y: 0))
                p.move(to: CGPoint(x: s - l, y: 0)); p.addLine(to: CGPoint(x: s, y: 0)); p.addLine(to: CGPoint(x: s, y: l))
                p.move(to: CGPoint(x: 0, y: s - l)); p.addLine(to: CGPoint(x: 0, y: s)); p.addLine(to: CGPoint(x: l, y: s))
                p.move(to: CGPoint(x: s - l, y: s)); p.addLine(to: CGPoint(x: s, y: s)); p.addLine(to: CGPoint(x: s, y: s - l))
            }
            .stroke(Theme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// The camera, reading QR codes.
struct ScannerView: UIViewRepresentable {
    let onCode: (String) -> Void

    static var isAvailable: Bool { AVCaptureDevice.default(for: .video) != nil }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        let session = AVCaptureSession()
        if let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(context.coordinator, queue: .main)
                output.metadataObjectTypes = [.qr]
            }
        }
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        context.coordinator.session = session
        nonisolated(unsafe) let running = session
        DispatchQueue.global(qos: .userInitiated).async { running.startRunning() }
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    static func dismantleUIView(_ uiView: PreviewView, coordinator: Coordinator) {
        coordinator.session?.stopRunning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let onCode: (String) -> Void
        var session: AVCaptureSession?
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            for case let object as AVMetadataMachineReadableCodeObject in metadataObjects {
                if let value = object.stringValue { onCode(value) }
            }
        }
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
