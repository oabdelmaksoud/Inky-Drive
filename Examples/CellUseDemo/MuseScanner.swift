// Adapted from MuseDive for iPhone (Sources/Device/QRCodeScannerView.swift, commit 9f3711b), Copyright 2026 notef,
// Apache License, Version 2.0. See NOTICE.

@preconcurrency import AVFoundation
import SwiftUI
import UIKit

/// Reads the pairing code that Muse Pair shows. The code is a credential: it is handed on and never kept here.
struct MuseScanner: View {
    let onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Group {
                if let problem {
                    ContentUnavailableView("Can’t scan", systemImage: "camera.fill", description: Text(problem))
                } else {
                    ScannerCamera(onCode: { code in dismiss(); onScanned(code) }, onError: { problem = $0 })
                        .ignoresSafeArea()
                        .overlay(alignment: .bottom) {
                            Text("Point the camera at the QR code in Muse Pair on your computer.")
                                .font(.footnote).foregroundStyle(.white).multilineTextAlignment(.center)
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .background(.black.opacity(0.65), in: Capsule()).padding(.bottom, 32)
                        }
                }
            }
            .navigationTitle("Scan Muse code").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct ScannerCamera: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onCode = onCode
        controller.onError = onError
        return controller
    }
    func updateUIViewController(_ controller: ScannerController, context: Context) {}
}

private final class ScannerController: UIViewController, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onError: ((String) -> Void)?
    private let session = AVCaptureSession()
    // Starting and stopping block, and must not overtake each other.
    private let queue = DispatchQueue(label: "muse.scanner")
    private var preview: AVCaptureVideoPreviewLayer?
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        Task { [weak self] in
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                self?.onError?("Allow camera access for Inky in Settings to scan the code.")
                return
            }
            self?.configure()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        finished = true
        halt()
    }

    private func halt() { queue.async { [session] in session.stopRunning() } }

    private func configure() {
        guard !finished else { return }
        let output = AVCaptureMetadataOutput()
        guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input), session.canAddOutput(output) else {
            onError?("The camera isn’t available.")
            return
        }
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        preview = layer
        queue.async { [session] in session.startRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !finished, let code = objects.first as? AVMetadataMachineReadableCodeObject,
              let value = code.stringValue, !value.isEmpty else { return }
        finished = true
        halt()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onCode?(value)
    }
}
