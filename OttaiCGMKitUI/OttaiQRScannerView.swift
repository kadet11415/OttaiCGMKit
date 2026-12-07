// OttaiQRScannerView.swift
// Camera QR scanner for the Ottai/Syai onboarding: scans the sensor MAC QR code
// (same flow as Dexcom G7 onboarding). Extracts a 12-hex-digit MAC from the
// payload (raw MAC, colon/space separated, or embedded in a URL).
import AVFoundation
import SwiftUI
import UIKit

/// Extracts a 12-hex-digit MAC from an arbitrary QR payload.
enum OttaiQRMAC {
    static func extract(from payload: String) -> String? {
        // 1) direct 12-hex run (optionally separated by colons/spaces)
        let separated = payload.replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
        if let m = separated.range(of: "[0-9A-Fa-f]{12}", options: .regularExpression) {
            return String(separated[m]).uppercased()
        }
        // 2) URL query parameters (e.g. ?mac=... / id=... / sn=...)
        if let url = URL(string: payload),
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            for item in comps.queryItems ?? [] {
                let key = item.name.lowercased()
                if key.contains("mac") || key.contains("id") || key.contains("sn") || key.contains("code"),
                   let value = item.value {
                    let cleaned = value.replacingOccurrences(of: ":", with: "")
                        .replacingOccurrences(of: " ", with: "")
                    if let m = cleaned.range(of: "[0-9A-Fa-f]{12}", options: .regularExpression) {
                        return String(cleaned[m]).uppercased()
                    }
                }
            }
        }
        return nil
    }
}

/// Full-screen camera QR scanner. Calls `onScan` with the raw payload string.
struct OttaiQRScannerView: View {
    var onScan: (String) -> Void
    var onCancel: () -> Void

    @State private var authorizationState: AVFoundationAuthorizationState = .unknown
    @State private var scanController = QRScanController()

    enum AVFoundationAuthorizationState {
        case unknown, authorized, denied
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch authorizationState {
            case .authorized:
                cameraPreview
                VStack {
                    Spacer()
                    Button {
                        onCancel()
                    } label: {
                        Label("Cancel", systemImage: "xmark.circle.fill")
                            .font(.title3.bold())
                            .foregroundColor(.white)
                            .padding(12)
                    }
                    .padding(.bottom, 30)
                }
            case .denied:
                deniedView
            case .unknown:
                ProgressView().progressViewStyle(.circular).tint(.white)
            }
        }
        .onAppear(perform: requestAccess)
        .onChange(of: authorizationState) { newValue in
            if newValue == .authorized { startScanning() }
        }
    }

    private var cameraPreview: some View {
        CameraPreviewView(scanController: scanController)
            .ignoresSafeArea()
    }

    private var deniedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.viewfinder").font(.system(size: 48)).foregroundColor(.secondary)
            Text("Camera access is required to scan the sensor QR code.")
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
            Button("Cancel", action: onCancel)
        }
        .padding()
    }

    private func requestAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            authorizationState = .authorized
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    authorizationState = granted ? .authorized : .denied
                }
            }
        default:
            authorizationState = .denied
        }
    }

    private func startScanning() {
        scanController.onPayload = { payload in
            DispatchQueue.main.async { onScan(payload) }
        }
        scanController.start()
    }
}

// MARK: - Capture session controller

final class QRScanController: NSObject, AVCaptureMetadataOutputObjectsDelegate {
    let session = AVCaptureSession()
    var onPayload: ((String) -> Void)?
    private let sessionQueue = DispatchQueue(label: "ottai.qr.scan.session")
    private var started = false

    func start() {
        sessionQueue.async { [weak self] in
            guard let self = self, !self.started else { return }
            self.started = true
            self.session.beginConfiguration()
            self.session.sessionPreset = .high
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                return
            }
            self.session.addInput(input)
            let output = AVCaptureMetadataOutput()
            output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            if self.session.canAddOutput(output) {
                self.session.addOutput(output)
                output.metadataObjectTypes = [.qr]
            }
            self.session.commitConfiguration()
            self.session.startRunning()
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.started else { return }
            self.started = false
            self.session.stopRunning()
        }
    }

    // MARK: AVCaptureMetadataOutputObjectsDelegate

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              object.type == .qr,
              let value = object.stringValue else { return }
        stop()
        onPayload?(value)
    }
}

// MARK: - Preview

struct CameraPreviewView: UIViewRepresentable {
    var scanController: QRScanController

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = scanController.session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {}

    final class PreviewUIView: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
