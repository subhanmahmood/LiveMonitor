import AVFoundation
import QuartzCore

struct VideoFormatOption: Identifiable, Hashable {
    /// Index into `AVCaptureDevice.formats`.
    let id: Int
    let width: Int32
    let height: Int32
    let maxFPS: Double
    let codec: String

    var label: String { "\(width)×\(height) · \(Int(maxFPS.rounded())) fps · \(codec)" }
}

struct CaptureDeviceInfo: Identifiable, Hashable {
    let id: String
    let name: String
}

/// Finds the USB (UVC) capture card, keeps the session running across plug/unplug,
/// and hands every frame to the renderer.
final class CaptureManager: NSObject, ObservableObject {
    enum Status: Equatable {
        case starting
        case permissionDenied
        case waitingForDevice
        case running
        case failed(String)
    }

    @Published private(set) var status: Status = .starting
    @Published private(set) var devices: [CaptureDeviceInfo] = []
    @Published private(set) var currentDeviceID: String?
    @Published private(set) var deviceName = ""
    @Published private(set) var formats: [VideoFormatOption] = []
    @Published private(set) var activeFormat: VideoFormatOption?
    @Published private(set) var measuredFPS: Double = 0

    let renderer = FrameRenderer()

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "LiveMonitor.session")
    private let videoQueue = DispatchQueue(label: "LiveMonitor.video", qos: .userInteractive)
    private let videoOutput = AVCaptureVideoDataOutput()
    private var observers: [NSObjectProtocol] = []
    private var started = false

    // sessionQueue only
    private var currentInput: AVCaptureDeviceInput?
    private var preferredDeviceID: String?

    // videoQueue only
    private var frameCount = 0
    private var fpsWindowStart: CFTimeInterval = 0

    enum CaptureError: LocalizedError {
        case cannotAddInput, cannotAddOutput
        var errorDescription: String? {
            switch self {
            case .cannotAddInput: return "The capture device couldn't be added to the session."
            case .cannotAddOutput: return "The video output couldn't be added to the session."
            }
        }
    }

    override init() {
        super.init()
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func start() {
        guard !started else { return }
        started = true

        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.sessionQueue.async { self.refreshDevices() }
            })
        }
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.sessionQueue.async {
                if self.currentInput != nil, !self.session.isRunning { self.session.startRunning() }
            }
        })

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            sessionQueue.async { self.refreshDevices() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.sessionQueue.async { self.refreshDevices() }
                } else {
                    self.onMain { self.status = .permissionDenied }
                }
            }
        default:
            status = .permissionDenied
        }
    }

    func selectDevice(id: String) {
        sessionQueue.async {
            self.preferredDeviceID = id
            guard let device = Self.externalDevices().first(where: { $0.uniqueID == id }) else { return }
            self.configure(device: device, formatID: nil)
        }
    }

    func selectFormat(_ option: VideoFormatOption) {
        sessionQueue.async {
            guard let device = self.currentInput?.device else { return }
            self.configure(device: device, formatID: option.id)
        }
    }

    // MARK: - Session (sessionQueue)

    private static func externalDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .video,
            position: .unspecified
        ).devices
    }

    private func refreshDevices() {
        let found = Self.externalDevices()
        let infos = found.map { CaptureDeviceInfo(id: $0.uniqueID, name: $0.localizedName) }
        onMain { self.devices = infos }

        if let current = currentInput?.device,
           found.contains(where: { $0.uniqueID == current.uniqueID }),
           session.isRunning {
            return // still connected and running
        }

        guard let device = found.first(where: { $0.uniqueID == preferredDeviceID }) ?? found.first else {
            teardown()
            return
        }
        configure(device: device, formatID: nil)
    }

    private func teardown() {
        session.beginConfiguration()
        if let input = currentInput { session.removeInput(input) }
        currentInput = nil
        session.commitConfiguration()
        if session.isRunning { session.stopRunning() }
        renderer.clear()
        onMain {
            self.status = .waitingForDevice
            self.currentDeviceID = nil
            self.deviceName = ""
            self.formats = []
            self.activeFormat = nil
            self.measuredFPS = 0
        }
    }

    private func configure(device: AVCaptureDevice, formatID: Int?) {
        session.beginConfiguration()
        do {
            if currentInput?.device.uniqueID != device.uniqueID {
                if let input = currentInput { session.removeInput(input) }
                currentInput = nil
                let input = try AVCaptureDeviceInput(device: device)
                guard session.canAddInput(input) else { throw CaptureError.cannotAddInput }
                session.addInput(input)
                currentInput = input
            }
            if !session.outputs.contains(videoOutput) {
                guard session.canAddOutput(videoOutput) else { throw CaptureError.cannotAddOutput }
                session.addOutput(videoOutput)
            }

            let options = Self.formatOptions(for: device)
            let chosen = formatID.flatMap { id in options.first { $0.id == id } } ?? Self.bestFormat(options)
            if let chosen { try apply(chosen, to: device) }

            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            preferredDeviceID = device.uniqueID

            let name = device.localizedName
            let id = device.uniqueID
            onMain {
                self.status = .running
                self.currentDeviceID = id
                self.deviceName = name
                self.formats = options
                self.activeFormat = chosen
            }
        } catch {
            session.commitConfiguration()
            let message = error.localizedDescription
            onMain { self.status = .failed(message) }
        }
    }

    private func apply(_ option: VideoFormatOption, to device: AVCaptureDevice) throws {
        guard device.formats.indices.contains(option.id) else { return }
        let format = device.formats[option.id]
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.activeFormat = format
        if let fastest = format.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) {
            device.activeVideoMinFrameDuration = fastest.minFrameDuration
        }
    }

    /// Every distinct resolution / frame-rate / codec the card offers, largest first.
    private static func formatOptions(for device: AVCaptureDevice) -> [VideoFormatOption] {
        var seen = Set<String>()
        var result: [VideoFormatOption] = []
        for (index, format) in device.formats.enumerated() {
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let fps = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            let option = VideoFormatOption(
                id: index,
                width: dims.width,
                height: dims.height,
                maxFPS: fps,
                codec: codecName(CMFormatDescriptionGetMediaSubType(format.formatDescription))
            )
            if seen.insert(option.label).inserted { result.append(option) }
        }
        return result.sorted {
            (Int($0.width) * Int($0.height), $0.maxFPS) > (Int($1.width) * Int($1.height), $1.maxFPS)
        }
    }

    /// Prefers smooth motion (50/60 fps) first, then resolution, then uncompressed over MJPEG.
    private static func bestFormat(_ options: [VideoFormatOption]) -> VideoFormatOption? {
        func score(_ o: VideoFormatOption) -> (Int, Int, Int, Double) {
            (o.maxFPS >= 49 ? 1 : 0, Int(o.width) * Int(o.height), o.codec == "MJPEG" ? 0 : 1, o.maxFPS)
        }
        return options.max { score($0) < score($1) }
    }

    private static func codecName(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        let raw = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        switch raw {
        case "420v", "420f": return "YUV 4:2:0"
        case "yuvs", "2vuy", "yuv2": return "YUV 4:2:2"
        case "jpeg", "dmb1", "mjpg": return "MJPEG"
        case "BGRA": return "RGB"
        default: return raw
        }
    }

    private func onMain(_ block: @escaping () -> Void) {
        DispatchQueue.main.async(execute: block)
    }
}

extension CaptureManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        renderer.render(pixelBuffer)

        frameCount += 1
        let now = CACurrentMediaTime()
        if fpsWindowStart == 0 { fpsWindowStart = now }
        let elapsed = now - fpsWindowStart
        if elapsed >= 1 {
            let fps = Double(frameCount) / elapsed
            frameCount = 0
            fpsWindowStart = now
            DispatchQueue.main.async { self.measuredFPS = fps }
        }
    }
}
