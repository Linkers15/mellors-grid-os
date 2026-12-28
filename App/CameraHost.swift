import AVFoundation
import SwiftUI

/// The camera behind `camera.view` and `camera.take`.
final class CameraHost: NSObject {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "camera")
    private var side = ""
    private var flash = "off"
    private var viewers = 0
    private var shots: [Int64: Shot] = [:]

    func show(side: String, flash: String) {
        queue.async { [self] in
            self.flash = flash
            guard side != self.side else { return }
            self.side = side
            configure()
        }
    }
    func appeared() {
        AVCaptureDevice.requestAccess(for: .video) { [self] ok in
            guard ok else { return OSModel.shared.toast("Allow the camera for Grid OS in iOS Settings.", from: "Camera") }
            queue.async { [self] in
                viewers += 1
                if session.inputs.isEmpty { configure() }
                if !session.isRunning, !session.inputs.isEmpty { session.startRunning() }
            }
        }
    }
    func disappeared() {
        queue.async { [self] in
            viewers = max(0, viewers - 1)
            if viewers == 0, session.isRunning { session.stopRunning() }
        }
    }
    private func configure() {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        session.inputs.forEach(session.removeInput)
        guard let d = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: side == "front" ? .front : .back), let i = try? AVCaptureDeviceInput(device: d), session.canAddInput(i) else { return }
        session.addInput(i)
        if session.outputs.isEmpty, session.canAddOutput(output) { session.addOutput(output) }
    }

    final class Shot: NSObject, AVCapturePhotoCaptureDelegate {
        let done: (Data?) -> Void
        init(_ d: @escaping (Data?) -> Void) { done = d }
        func photoOutput(_ o: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) { done(error == nil ? photo.fileDataRepresentation() : nil) }
    }

    func take(_ path: String, _ p: GridProcess, quality: String, mirror: Bool) throws -> JSON {
        let orientation: AVCaptureVideoOrientation = waitForMain(p) { done in
            switch Presenter.window?.windowScene?.interfaceOrientation {
            case .landscapeLeft: done(.landscapeLeft)
            case .landscapeRight: done(.landscapeRight)
            default: done(.portrait)
            }
        } ?? .portrait
        let box = AnswerBox<Data?>()
        queue.async { [self] in
            guard session.isRunning, let link = output.connection(with: .video), link.isActive else { return box.set(nil) }
            if link.isVideoOrientationSupported { link.videoOrientation = orientation }
            if link.isVideoMirroringSupported { link.automaticallyAdjustsVideoMirroring = false; link.isVideoMirrored = side == "front" && mirror }
            let s = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            let mode: AVCaptureDevice.FlashMode = flash == "on" ? .on : flash == "auto" ? .auto : .off
            if output.supportedFlashModes.contains(mode) { s.flashMode = mode }
            let id = s.uniqueID
            let shot = Shot { [self] d in box.set(d); queue.async { self.shots[id] = nil } }
            shots[id] = shot
            output.capturePhoto(with: s, delegate: shot)
        }
        guard box.ready.wait(timeout: .now() + 15) == .success, let found = box.value, var data = found else { throw MLXError("The camera is not ready. Show camera.view first, and allow the camera in iOS Settings", kind: "DeviceError") }
        if quality != "high", let i = ImageStore.decode(data, quality == "low" ? 1280 : 2400), let j = i.jpegData(compressionQuality: 0.8) { data = j }
        try p.kernel.fs.write(path, data, owner: p.appID)
        if OSModel.shared.flag("sound.haptics") { DispatchQueue.main.async { UIImpactFeedbackGenerator(style: .medium).impactOccurred() } }
        return .str(path)
    }
}

struct CameraNodeView: View {
    let node: ViewNode
    @EnvironmentObject var os: OSModel
    var body: some View {
        Preview(session: os.camera.session)
            .overlay {
                if os.flag("camera.grid") {
                    GeometryReader { g in
                        Path { p in
                            for i in 1...2 {
                                let x = g.size.width * CGFloat(i) / 3, y = g.size.height * CGFloat(i) / 3
                                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: g.size.height))
                                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: g.size.width, y: y))
                            }
                        }
                        .stroke(Color.white.opacity(0.4), lineWidth: 0.7)
                    }
                }
            }
            .onAppear { update(side, flash); os.camera.appeared() }
            .onDisappear { os.camera.disappeared() }
            // The changed value comes from the parameter; `node` in these closures is still the old one.
            .onChange(of: side) { update($0, flash) }
            .onChange(of: flash) { update(side, $0) }
    }
    private var side: String { node.text("side") ?? "back" }
    private var flash: String { node.text("flash") ?? "off" }
    private func update(_ side: String, _ flash: String) { os.camera.show(side: side, flash: flash) }

    struct Preview: UIViewRepresentable {
        let session: AVCaptureSession
        final class Box: UIView {
            override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
            var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
            override func layoutSubviews() {
                super.layoutSubviews()
                guard let c = preview.connection, c.isVideoOrientationSupported else { return }
                switch window?.windowScene?.interfaceOrientation {
                case .landscapeLeft: c.videoOrientation = .landscapeLeft
                case .landscapeRight: c.videoOrientation = .landscapeRight
                default: c.videoOrientation = .portrait
                }
            }
        }
        func makeUIView(context: Context) -> Box { let b = Box(); b.backgroundColor = .black; b.preview.session = session; b.preview.videoGravity = .resizeAspectFill; return b }
        func updateUIView(_ v: Box, context: Context) {}
    }
}
