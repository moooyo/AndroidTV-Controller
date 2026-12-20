import AVFoundation
import SwiftUI

/// Lightweight zero-dependency AVFoundation QR code scanner sheet matching the dark Apple TV Remote aesthetic.
/// Scans `orchardremote://pair?host=...&port=...&name=...&challengeId=...&code=...` displayed by Tx5Companion on TV.
struct QRCodeScannerView: View {
    @Environment(\.dismiss) private var dismiss

    let onScannedCode: (String) -> Void

    @State private var cameraError: String?
    @State private var didScan = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let cameraError {
                VStack(spacing: 14) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(.white.opacity(0.6))
                    Text(cameraError)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button("Close") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                CameraPreviewRepresentable(
                    onScanned: { code in
                        guard !didScan else { return }
                        didScan = true
                        HapticsEngine.shared.success()
                        onScannedCode(code)
                        dismiss()
                    },
                    onError: { message in
                        cameraError = message
                    }
                )
                .ignoresSafeArea()

                // Minimal dark reticle overlay
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(.ultraThinMaterial))
                        }
                        .accessibilityLabel("Close")
                        .padding(.trailing, 20)
                        .padding(.top, 18)
                    }

                    Spacer()

                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.85), lineWidth: 2.5)
                        .frame(width: 248, height: 248)
                        .shadow(color: .black.opacity(0.6), radius: 18)

                    Text("Scan the QR code shown in Tx5Companion on TV")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .padding(.top, 24)

                    Spacer()
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct CameraPreviewRepresentable: UIViewControllerRepresentable {
    let onScanned: (String) -> Void
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let vc = QRScannerViewController()
        vc.onScanned = onScanned
        vc.onError = onError
        return vc
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

private final class QRMetadataDelegate: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    var onValue: (@Sendable (String) -> Void)?

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = readable.stringValue,
              !value.isEmpty else {
            return
        }
        onValue?(value)
    }
}

private final class QRScannerViewController: UIViewController {
    var onScanned: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let metadataDelegate = QRMetadataDelegate()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let sessionQueue = DispatchQueue(label: "dev.moooyo.orchardremote.qr")

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        checkPermissionAndConfigure()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let captureSession = session
        sessionQueue.async {
            if captureSession.isRunning {
                captureSession.stopRunning()
            }
        }
    }

    private func checkPermissionAndConfigure() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor [weak self] in
                    if granted {
                        self?.configureSession()
                    } else {
                        self?.onError?(String(localized: "Camera permission is required to scan the TV pairing QR code."))
                    }
                }
            }
        default:
            onError?(String(localized: "Camera access is disabled. Enable Camera permission for AndroidTV Remote in Settings."))
        }
    }

    private func configureSession() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            onError?(String(localized: "Unable to access camera on this device."))
            return
        }

        let output = AVCaptureMetadataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            onError?(String(localized: "Unable to initialize QR code scanner."))
            return
        }

        let captureSession = session
        let queue = sessionQueue
        metadataDelegate.onValue = { [weak self] value in
            queue.async {
                if captureSession.isRunning {
                    captureSession.stopRunning()
                }
            }
            Task { @MainActor [weak self] in
                self?.onScanned?(value)
            }
        }

        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(metadataDelegate, queue: DispatchQueue.main)
        output.metadataObjectTypes = [.qr]
        session.commitConfiguration()

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        sessionQueue.async {
            captureSession.startRunning()
        }
    }
}
