// SPDX-License-Identifier: AGPL-3.0-or-later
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
    private let message = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        message.text = "Point your iPhone camera at the bike pairing QR"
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
        AVCaptureDevice.requestAccess(for: .video) { [weak self] approved in
            guard approved else {
                DispatchQueue.main.async { self?.message.text = "Camera permission denied — paste QR instead" }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.configureCamera() }
        }
    }

    private func configureCamera() {
        guard let camera = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else { return }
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
