// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import SwiftUI
import AVFoundation

struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    var onClose: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }
    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onClose = onClose
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: ScannerController, context: Context) {}

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let onCode: (String) -> Void
        private var scanned = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }
        func metadataOutput(_ output: AVCaptureMetadataOutput,
                            didOutput metadataObjects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard !scanned,
                  let first = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = first.stringValue else { return }
            scanned = true
            DispatchQueue.main.async { self.onCode(value) }
        }
    }
}

final class ScannerController: UIViewController {
    var onClose: (() -> Void)?
    weak var delegate: AVCaptureMetadataOutputObjectsDelegate?
    private let session = AVCaptureSession()
    private var layer: AVCaptureVideoPreviewLayer?
    private var camera: AVCaptureDevice?
    private let message = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        message.text = String(localized: "Point your iPhone camera at the bike pairing QR · tap to focus")
        message.textAlignment = .center
        message.numberOfLines = 0
        message.textColor = .white
        message.font = .systemFont(ofSize: 16)
        message.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(message)
        NSLayoutConstraint.activate([
            message.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            message.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            message.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -30)
        ])
        let cancel = UIButton(type: .system)
        cancel.setTitle("Close", for: .normal)
        cancel.tintColor = .white
        cancel.translatesAutoresizingMaskIntoConstraints = false
        cancel.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(cancel)
        NSLayoutConstraint.activate([
            cancel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -25),
            cancel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10)
        ])
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapToFocus(_:))))
        AVCaptureDevice.requestAccess(for: .video) { [weak self] approved in
            guard approved else {
                DispatchQueue.main.async { self?.message.text = String(localized: "Camera permission denied — paste QR instead") }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.configureCamera() }
        }
    }

    private func configureCamera() {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else { return }
        self.camera = camera
        configureFocus(camera)
        session.beginConfiguration()
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(delegate, queue: .main)
            output.metadataObjectTypes = [.qr]
        }
        session.commitConfiguration()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let preview = AVCaptureVideoPreviewLayer(session: self.session)
            preview.videoGravity = .resizeAspectFill
            self.view.layer.insertSublayer(preview, at: 0)
            preview.frame = self.view.bounds
            self.layer = preview
        }
        session.startRunning()
    }
    /// Continuous near-range autofocus, plus Apple's recommended zoom for code scanning: modern
    /// iPhones can't focus closer than ~15–20 cm, so zoom in until a ~4 cm QR fills half the
    /// preview at that minimum focus distance and the user naturally holds the phone far enough.
    private func configureFocus(_ camera: AVCaptureDevice) {
        guard (try? camera.lockForConfiguration()) != nil else { return }
        defer { camera.unlockForConfiguration() }
        if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
        if camera.isAutoFocusRangeRestrictionSupported { camera.autoFocusRangeRestriction = .near }
        if camera.isSmoothAutoFocusSupported { camera.isSmoothAutoFocusEnabled = false }
        if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }

        let minFocusMM = Float(camera.minimumFocusDistance)
        guard minFocusMM > 0 else { return }
        let codeSizeMM: Float = 40, fill: Float = 0.5
        let halfFOV = camera.activeFormat.videoFieldOfView / 2 * .pi / 180
        let subjectMM = (codeSizeMM / fill) / tan(halfFOV)
        guard subjectMM < minFocusMM else { return }
        let zoom = CGFloat(minFocusMM / subjectMM)
        camera.videoZoomFactor = min(max(1, zoom), min(4, camera.activeFormat.videoMaxZoomFactor))
    }

    @objc private func tapToFocus(_ gesture: UITapGestureRecognizer) {
        guard let camera, let layer else { return }
        let point = layer.captureDevicePointConverted(fromLayerPoint: gesture.location(in: view))
        DispatchQueue.global(qos: .userInitiated).async {
            guard (try? camera.lockForConfiguration()) != nil else { return }
            defer { camera.unlockForConfiguration() }
            if camera.isFocusPointOfInterestSupported {
                camera.focusPointOfInterest = point
                camera.focusMode = camera.isFocusModeSupported(.continuousAutoFocus) ? .continuousAutoFocus : .autoFocus
            }
            if camera.isExposurePointOfInterestSupported {
                camera.exposurePointOfInterest = point
                camera.exposureMode = .continuousAutoExposure
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layer?.frame = view.bounds
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.session.stopRunning() }
    }
    @objc private func closeTapped() { onClose?() }
}
