import SwiftUI
import AVFoundation
import Photos
import CoreImage
import UIKit

enum CaptureMode: String, CaseIterable, Identifiable {
    case photo, video
    var id: Self { self }
    var title: String { self == .photo ? "사진" : "동영상" }
    var icon: String { self == .photo ? "camera" : "video" }
}

enum CameraSide: String, CaseIterable, Identifiable {
    case front, back
    var id: Self { self }
    var title: String { self == .front ? "전면" : "후면" }
    var position: AVCaptureDevice.Position { self == .front ? .front : .back }
    var opposite: CameraSide { self == .front ? .back : .front }
}

struct CapturedPhoto {
    let side: CameraSide
    let image: UIImage
}

enum CaptureAspectRatio: String, CaseIterable, Identifiable {
    case standard = "3:4"
    case story = "9:16"

    var id: Self { self }
    var canvasSize: CGSize {
        CGSize(width: 1080, height: self == .standard ? 1440 : 1920)
    }
    var value: CGFloat { canvasSize.width / canvasSize.height }
}

enum PiPCorner: CaseIterable {
    case topLeading, topTrailing, bottomLeading, bottomTrailing

    var isTrailing: Bool { self == .topTrailing || self == .bottomTrailing }
    var isBottom: Bool { self == .bottomLeading || self == .bottomTrailing }
}

struct CaptureResult: Identifiable {
    enum Kind {
        case photos([CapturedPhoto], aspectRatio: CaptureAspectRatio)
        case video(URL, aspectRatio: CaptureAspectRatio)
    }
    let id = UUID()
    let kind: Kind

    func shareItems(primaryIndex: Int, corner: PiPCorner) -> [Any] {
        switch kind {
        case .photos(let photos, let aspectRatio):
            [PhotoCompositor.render(photos: photos, aspectRatio: aspectRatio, primaryIndex: primaryIndex, corner: corner)]
        case .video(let url, _): [url]
        }
    }

    @MainActor func shareToInstagramStory(primaryIndex: Int, corner: PiPCorner) async -> String? {
        guard let appID = Bundle.main.object(forInfoDictionaryKey: "FacebookAppID") as? String,
              !appID.isEmpty,
              let url = URL(string: "instagram-stories://share?source_application=\(appID)") else {
            return "Instagram 공유 설정을 확인해 주세요."
        }
        guard UIApplication.shared.canOpenURL(url) else {
            return "Instagram 앱을 설치한 후 다시 시도해 주세요."
        }
        let item: [String: Data]
        switch kind {
        case .photos(let photos, let aspectRatio):
            let image = PhotoCompositor.render(photos: photos, aspectRatio: aspectRatio, primaryIndex: primaryIndex, corner: corner)
            guard let imageData = image.jpegData(compressionQuality: 0.95) else {
                return "공유할 사진을 준비하지 못했어요."
            }
            item = ["com.instagram.sharedSticker.backgroundImage": imageData]
        case .video(let videoURL, _):
            do {
                item = ["com.instagram.sharedSticker.backgroundVideo": try await instagramVideoData(from: videoURL)]
            } catch {
                return "공유할 동영상을 준비하지 못했어요."
            }
        }
        UIPasteboard.general.setItems(
            [item],
            options: [.expirationDate: Date().addingTimeInterval(5 * 60), .localOnly: true]
        )
        let opened = await UIApplication.shared.open(url)
        return opened ? nil : "Instagram을 열지 못했어요. 다시 시도해 주세요."
    }

    @MainActor private func instagramVideoData(from url: URL) async throws -> Data {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1920x1080) else {
            throw CameraError.recordingFailed
        }
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let storyLimit = CMTime(seconds: 20, preferredTimescale: 600)
        exporter.timeRange = CMTimeRange(start: .zero, duration: min(duration, storyLimit))
        if #available(iOS 18.0, *) {
            try await exporter.export(to: outputURL, as: .mp4)
        } else {
            exporter.outputURL = outputURL
            exporter.outputFileType = .mp4
            await exporter.export()
            guard exporter.status == .completed else { throw exporter.error ?? CameraError.recordingFailed }
        }
        return try Data(contentsOf: outputURL)
    }

    @MainActor func saveToPhotoLibrary(primaryIndex: Int, corner: PiPCorner) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw CameraError.photoLibraryDenied }
        try await PHPhotoLibrary.shared().performChanges {
            switch kind {
            case .photos(let photos, let aspectRatio):
                let image = PhotoCompositor.render(photos: photos, aspectRatio: aspectRatio, primaryIndex: primaryIndex, corner: corner)
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            case .video(let url, _): PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }
        }
    }
}

private enum PhotoCompositor {
    static func render(photos: [CapturedPhoto], aspectRatio: CaptureAspectRatio, primaryIndex: Int, corner: PiPCorner) -> UIImage {
        guard !photos.isEmpty else { return UIImage() }
        let canvasSize = aspectRatio.canvasSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: canvasSize, format: format).image { rendererContext in
            UIColor.black.setFill()
            rendererContext.fill(CGRect(origin: .zero, size: canvasSize))
            let safePrimary = photos.indices.contains(primaryIndex) ? primaryIndex : 0
            drawAspectFill(photos[safePrimary].image, in: CGRect(origin: .zero, size: canvasSize))

            guard photos.count > 1 else { return }
            let secondaryIndex = safePrimary == 0 ? 1 : 0
            let margin: CGFloat = 38
            let pipSize = CGSize(width: 335, height: 447)
            let origin = CGPoint(
                x: corner.isTrailing ? canvasSize.width - margin - pipSize.width : margin,
                y: corner.isBottom ? canvasSize.height - margin - pipSize.height : margin
            )
            let pipRect = CGRect(origin: origin, size: pipSize)
            let path = UIBezierPath(roundedRect: pipRect, cornerRadius: 44)
            rendererContext.cgContext.saveGState()
            path.addClip()
            drawAspectFill(photos[secondaryIndex].image, in: pipRect)
            rendererContext.cgContext.restoreGState()
            UIColor.black.setStroke()
            path.lineWidth = 9
            path.stroke()
        }
    }

    private static func drawAspectFill(_ image: UIImage, in rect: CGRect) {
        let scale = max(rect.width / image.size.width, rect.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2,
            width: size.width,
            height: size.height
        ))
    }
}

enum CameraError: LocalizedError {
    case cameraDenied, microphoneDenied, cameraUnavailable, multiCamUnavailable
    case configurationFailed, captureFailed, recordingFailed, photoLibraryDenied
    var errorDescription: String? {
        switch self {
        case .cameraDenied: "설정에서 카메라 접근을 허용해 주세요."
        case .microphoneDenied: "동영상 녹화를 위해 설정에서 마이크 접근을 허용해 주세요."
        case .cameraUnavailable: "사용 가능한 카메라를 찾지 못했습니다."
        case .multiCamUnavailable: "이 기기는 전·후면 동시 촬영을 지원하지 않습니다."
        case .configurationFailed: "카메라를 구성하지 못했습니다."
        case .captureFailed: "사진 촬영에 실패했습니다."
        case .recordingFailed: "동영상 녹화에 실패했습니다."
        case .photoLibraryDenied: "설정에서 사진 추가 권한을 허용해 주세요."
        }
    }
}

@MainActor final class CameraController: ObservableObject {
    let photoSession = AVCaptureSession()
    let multiSession = AVCaptureMultiCamSession()
    @Published var result: CaptureResult?
    @Published var errorMessage: String?
    @Published var isBusy = false
    @Published var countdown = 0
    @Published var isRecording = false
    @Published var recordingTime: Double = 0
    @Published var zoomFactor: CGFloat = 1
    @Published var minimumZoom: CGFloat = 1
    @Published var maximumZoom: CGFloat = 5
    @Published var multiCamSupported = AVCaptureMultiCamSession.isMultiCamSupported
    @Published private(set) var isCameraAuthorized = false
    @Published var isVideoReady = false
    @Published private(set) var videoSetupFailed = false
    @Published private(set) var videoZoom: [CameraSide: CGFloat] = [:]
    @Published private(set) var videoMinimumZoom: [CameraSide: CGFloat] = [:]
    @Published private(set) var videoZoomLimits: [CameraSide: CGFloat] = [:]
    @Published var waitingImage: UIImage?
    @Published var shutterFlashVisible = false
    @Published var frontFlashVisible = false
    @Published var flashEnabled = false

    private let sessionQueue = DispatchQueue(label: "com.donotbereal.camera.session", qos: .userInitiated)
    private let sampleQueue = DispatchQueue(label: "com.donotbereal.camera.samples", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let silentFrameOutput = AVCaptureVideoDataOutput()
    private var photoInput: AVCaptureDeviceInput?
    private var photoDelegate: PhotoDelegate?
    private var silentFrameDelegate: SilentFrameDelegate?
    private var timer: Timer?
    private var recorder: MultiCamRecorder?
    private var backInput: AVCaptureDeviceInput?
    private var frontInput: AVCaptureDeviceInput?
    private var backVideoOutput: AVCaptureVideoDataOutput?
    private var frontVideoOutput: AVCaptureVideoDataOutput?
    private var audioOutput: AVCaptureAudioDataOutput?
    private weak var backPreviewLayer: AVCaptureVideoPreviewLayer?
    private weak var frontPreviewLayer: AVCaptureVideoPreviewLayer?
    private var previewRotations: [CameraSide: (AVCaptureDevice.RotationCoordinator, NSKeyValueObservation)] = [:]
    private var captureRotations: [CameraSide: AVCaptureDevice.RotationCoordinator] = [:]
    private var videoPreparationID = UUID()
    private var currentSide: CameraSide = .front
    private var rearOneXZoom: CGFloat = 1
    private var previousScreenBrightness: CGFloat?
    private(set) var zoomAtGestureStart: CGFloat = 1

    var displayedZoomFactor: CGFloat { zoomFactor / rearOneXZoom }

    func prepare(for mode: CaptureMode, side: CameraSide) async {
        let preparationID = videoPreparationID
        guard await requestAccess(for: .video) else { errorMessage = CameraError.cameraDenied.localizedDescription; return }
        guard preparationID == videoPreparationID else { return }
        changeMode(to: mode, side: side)
        isCameraAuthorized = true
    }

    func changeMode(to mode: CaptureMode, side: CameraSide) {
        stopSessions()
        isVideoReady = false
        videoSetupFailed = false
        videoPreparationID = UUID()
        if mode == .photo { selectCamera(side, reconfigure: true) }
        else {
            guard multiCamSupported else { return }
            let preparationID = videoPreparationID
            Task {
                let microphoneAllowed = await requestAccess(for: .audio)
                guard self.videoPreparationID == preparationID else { return }
                guard microphoneAllowed else {
                    videoSetupFailed = true
                    errorMessage = CameraError.microphoneDenied.localizedDescription
                    return
                }
                configureMultiCam(preparationID: preparationID)
            }
        }
    }

    func selectCamera(_ side: CameraSide, reconfigure: Bool = false) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            do {
                if reconfigure || self.currentSide != side || self.photoInput == nil {
                    try self.configurePhotoSession(side: side)
                }
                if !self.photoSession.isRunning { self.photoSession.startRunning() }
                let device = self.photoInput?.device
                Task { @MainActor in self.updateZoomRange(device: device, side: side) }
            } catch { Task { @MainActor in self.errorMessage = error.localizedDescription } }
        }
    }

    func capturePair(startingWith side: CameraSide, aspectRatio: CaptureAspectRatio) {
        guard !isBusy else { return }
        isBusy = true
        waitingImage = nil
        sessionQueue.async { [weak self] in
            guard let self else { return }
            do {
                if self.currentSide != side || self.photoInput == nil {
                    try self.configurePhotoSession(side: side)
                }
                if !self.photoSession.isRunning { self.photoSession.startRunning() }
                self.capturePhoto(side: side) { firstResult in
                    switch firstResult {
                    case .failure(let error): self.finishWithError(error)
                    case .success(let first):
                        Task { @MainActor in
                            self.waitingImage = first.image
                            self.sessionQueue.async {
                                do {
                                    try self.configurePhotoSession(side: side.opposite, useWidestZoom: true)
                                    Task { @MainActor in self.beginCountdown() }
                                    self.sessionQueue.asyncAfter(deadline: .now() + 2) {
                                        self.captureSilentFrame(side: side.opposite) { secondResult in
                                            switch secondResult {
                                            case .failure(let error): self.finishWithError(error)
                                            case .success(let second):
                                                self.sessionQueue.async { try? self.configurePhotoSession(side: side) }
                                                Task { @MainActor in
                                                    self.countdown = 0; self.isBusy = false; self.waitingImage = nil
                                                    self.result = CaptureResult(kind: .photos([first, second], aspectRatio: aspectRatio))
                                                }
                                            }
                                        }
                                    }
                                } catch { self.finishWithError(error) }
                            }
                        }
                    }
                }
            } catch { self.finishWithError(error) }
        }
    }

    func setZoom(_ value: CGFloat) {
        zoomFactor = min(max(value, minimumZoom), maximumZoom)
        let target = zoomFactor
        sessionQueue.async { [weak self] in
            guard let device = self?.photoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = min(max(target, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
                device.unlockForConfiguration()
            } catch {}
        }
    }
    func finishZoomGesture() { zoomAtGestureStart = zoomFactor }

    func toggleRearZoom() {
        let isAtOneX = abs(displayedZoomFactor - 1) < 0.05
        setZoom(isAtOneX ? minimumZoom : rearOneXZoom)
        finishZoomGesture()
    }

    func setVideoZoom(_ value: CGFloat, side: CameraSide) {
        guard isVideoReady, let limit = videoZoomLimits[side],
              let minimum = videoMinimumZoom[side],
              let device = (side == .front ? frontInput : backInput)?.device else { return }
        let zoom = min(max(value, minimum), limit)
        videoZoom[side] = zoom
        sessionQueue.async { [weak self] in
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.videoZoomFactor = min(device.minAvailableVideoZoomFactor * zoom / minimum, device.maxAvailableVideoZoomFactor)
            } catch {
                Task { @MainActor in self?.errorMessage = error.localizedDescription }
            }
        }
    }

    func toggleVideoZoom(side: CameraSide) {
        let minimum = videoMinimumZoom[side, default: 1]
        let alternate = minimum < 1 ? minimum : min(2, videoZoomLimits[side, default: 1])
        setVideoZoom(abs(videoZoom[side, default: 1] - 1) < 0.05 ? alternate : 1, side: side)
    }

    func startRecording(primary: CameraSide, aspectRatio: CaptureAspectRatio) {
        guard isVideoReady, !isRecording, !isBusy,
              backVideoOutput != nil, frontVideoOutput != nil,
              let backRotation = captureRotations[.back],
              let frontRotation = captureRotations[.front] else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DoNotBeReal-\(UUID().uuidString).mov")
        let recorder = MultiCamRecorder(
            outputURL: url, callbackQueue: sampleQueue, primary: primary, aspectRatio: aspectRatio,
            backAngle: backRotation.videoRotationAngleForHorizonLevelCapture,
            frontAngle: frontRotation.videoRotationAngleForHorizonLevelCapture
        )
        self.recorder = recorder
        recorder.identify(back: backVideoOutput, front: frontVideoOutput, audio: audioOutput)
        recorder.start()
        backVideoOutput?.setSampleBufferDelegate(recorder, queue: sampleQueue)
        frontVideoOutput?.setSampleBufferDelegate(recorder, queue: sampleQueue)
        audioOutput?.setSampleBufferDelegate(recorder, queue: sampleQueue)
        isRecording = true; recordingTime = 0
        let startedAt = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                let duration = MultiCamRecorder.maximumDuration.seconds
                self.recordingTime = min(ProcessInfo.processInfo.systemUptime - startedAt, duration)
                if self.recordingTime >= duration { self.stopRecording() }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stopRecording() {
        guard isRecording, let activeRecorder = recorder else { return }
        let aspectRatio = activeRecorder.aspectRatio
        isRecording = false; timer?.invalidate(); timer = nil
        isBusy = true
        recorder = nil
        activeRecorder.stop { [weak self] outcome in
            Task { @MainActor in
                guard let self else { return }
                self.backVideoOutput?.setSampleBufferDelegate(nil, queue: nil)
                self.frontVideoOutput?.setSampleBufferDelegate(nil, queue: nil)
                self.audioOutput?.setSampleBufferDelegate(nil, queue: nil)
                self.isBusy = false
                switch outcome {
                case .success(let url): self.result = CaptureResult(kind: .video(url, aspectRatio: aspectRatio))
                case .failure(let error): self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func attachPreviewLayers(back: AVCaptureVideoPreviewLayer, front: AVCaptureVideoPreviewLayer) {
        backPreviewLayer = back
        frontPreviewLayer = front
        sessionQueue.async { [weak self] in
            self?.connectPreviewLayersIfPossible()
        }
    }

    private func connectPreviewLayersIfPossible() {
        guard let back = backPreviewLayer, let front = frontPreviewLayer,
              let backInput, let frontInput else { return }
        multiSession.beginConfiguration()
        let previews: [(CameraSide, AVCaptureVideoPreviewLayer, AVCaptureDeviceInput)] = [
            (.back, back, backInput), (.front, front, frontInput)
        ]
        for (_, layer, input) in previews where layer.connection == nil {
            guard let port = input.ports.first(where: { $0.mediaType == .video }) else { continue }
            let connection = AVCaptureConnection(inputPort: port, videoPreviewLayer: layer)
            guard multiSession.canAddConnection(connection) else { continue }
            multiSession.addConnection(connection)
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
        }
        multiSession.commitConfiguration()
        let connectedPreviews = previews.compactMap { side, layer, input in
            layer.connection.map { (side, layer, input.device, $0) }
        }
        Task { @MainActor in
            for (side, layer, device, connection) in connectedPreviews where layer.connection === connection {
                let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
                let observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) {
                    [weak connection, weak layer] coordinator, _ in
                    guard let connection, layer?.connection === connection else { return }
                    let angle = coordinator.videoRotationAngleForHorizonLevelPreview
                    if connection.isVideoRotationAngleSupported(angle) {
                        connection.videoRotationAngle = angle
                    }
                }
                self.previewRotations[side] = (coordinator, observation)
            }
        }
    }

    private func requestAccess(for type: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: type)
        default: false
        }
    }

    private func stopSessions() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.photoSession.isRunning { self.photoSession.stopRunning() }
            if self.multiSession.isRunning { self.multiSession.stopRunning() }
        }
    }

    private func configurePhotoSession(side: CameraSide, useWidestZoom: Bool = false) throws {
        let device = try photoDevice(for: side)
        let input = try AVCaptureDeviceInput(device: device)
        photoSession.beginConfiguration(); defer { photoSession.commitConfiguration() }
        photoSession.sessionPreset = .photo
        photoSession.inputs.forEach(photoSession.removeInput)
        if !photoSession.outputs.contains(where: { $0 === photoOutput }), photoSession.canAddOutput(photoOutput) {
            photoSession.addOutput(photoOutput)
        }
        if !photoSession.outputs.contains(where: { $0 === silentFrameOutput }), photoSession.canAddOutput(silentFrameOutput) {
            silentFrameOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            silentFrameOutput.alwaysDiscardsLateVideoFrames = true
            photoSession.addOutput(silentFrameOutput)
        }
        photoOutput.maxPhotoQualityPrioritization = .speed
        if photoOutput.isResponsiveCaptureSupported {
            photoOutput.isResponsiveCaptureEnabled = true
        }
        if photoOutput.isFastCapturePrioritizationSupported {
            photoOutput.isFastCapturePrioritizationEnabled = true
        }
        guard photoSession.canAddInput(input) else { throw CameraError.configurationFailed }
        photoSession.addInput(input)
        if let connection = silentFrameOutput.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        photoInput = input
        currentSide = side
        if useWidestZoom { setWidestZoom(on: device) }
        else { setInitialPhotoZoom(on: device, side: side) }
    }

    private func capturePhoto(side: CameraSide, completion: @escaping (Result<CapturedPhoto, Error>) -> Void) {
        let settings = AVCapturePhotoSettings()
        let useFrontScreenFlash = side == .front && flashEnabled
        settings.flashMode = side == .back && flashEnabled && photoInput?.device.hasFlash == true ? .on : .off
        settings.photoQualityPrioritization = .speed
        let delegate = PhotoDelegate(side: side, willCapture: { [weak self] in
            guard !useFrontScreenFlash else { return }
            Task { @MainActor in self?.showShutterFlash() }
        }) { [weak self] result in
            if useFrontScreenFlash { Task { @MainActor in self?.endFrontFlash() } }
            completion(result)
            self?.photoDelegate = nil
        }
        photoDelegate = delegate
        if useFrontScreenFlash {
            Task { @MainActor in
                self.beginFrontFlash()
                self.sessionQueue.asyncAfter(deadline: .now() + 0.22) {
                    self.photoOutput.capturePhoto(with: settings, delegate: delegate)
                }
            }
        } else {
            photoOutput.capturePhoto(with: settings, delegate: delegate)
        }
    }

    private func captureSilentFrame(side: CameraSide, completion: @escaping (Result<CapturedPhoto, Error>) -> Void) {
        let useFrontScreenFlash = side == .front && flashEnabled
        let useBackTorch = side == .back && flashEnabled && photoInput?.device.hasTorch == true
        let delegate = SilentFrameDelegate(side: side) { [weak self] result in
            self?.silentFrameOutput.setSampleBufferDelegate(nil, queue: nil)
            self?.silentFrameDelegate = nil
            if useFrontScreenFlash { Task { @MainActor in self?.endFrontFlash() } }
            if useBackTorch { self?.setTorch(enabled: false) }
            completion(result)
        }
        silentFrameDelegate = delegate
        let beginCapturingFrame = { [weak self] in
            guard let self else { return }
            self.silentFrameOutput.setSampleBufferDelegate(delegate, queue: self.sampleQueue)
        }
        if useFrontScreenFlash {
            Task { @MainActor in
                self.beginFrontFlash()
                self.sessionQueue.asyncAfter(deadline: .now() + 0.22, execute: beginCapturingFrame)
            }
        } else if useBackTorch {
            setTorch(enabled: true)
            sessionQueue.asyncAfter(deadline: .now() + 0.18, execute: beginCapturingFrame)
        } else {
            beginCapturingFrame()
        }
    }

    private func showShutterFlash() {
        shutterFlashVisible = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { [weak self] in
            self?.shutterFlashVisible = false
        }
    }

    private func beginFrontFlash() {
        previousScreenBrightness = UIScreen.main.brightness
        UIScreen.main.brightness = 1
        frontFlashVisible = true
    }

    private func endFrontFlash() {
        frontFlashVisible = false
        if let previousScreenBrightness {
            UIScreen.main.brightness = previousScreenBrightness
            self.previousScreenBrightness = nil
        }
    }

    private func setTorch(enabled: Bool) {
        guard let device = photoInput?.device, device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            if enabled {
                try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
            } else {
                device.torchMode = .off
            }
            device.unlockForConfiguration()
        } catch {}
    }

    private func configureMultiCam(preparationID: UUID) {
        guard AVCaptureMultiCamSession.isMultiCamSupported else {
            multiCamSupported = false; errorMessage = CameraError.multiCamUnavailable.localizedDescription; return
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            do {
                let discovery = AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTrueDepthCamera],
                    mediaType: .video,
                    position: .unspecified
                )
                let pairs = discovery.supportedMultiCamDeviceSets.filter { devices in
                    devices.count == 2 && devices.contains { $0.position == .front } && devices.contains { $0.position == .back }
                }
                let pair = pairs.first { devices in
                    devices.contains { $0.deviceType == .builtInUltraWideCamera }
                        && devices.contains { $0.position == .front && $0.deviceType == .builtInWideAngleCamera }
                } ?? pairs.first { devices in
                    devices.allSatisfy { $0.deviceType == .builtInWideAngleCamera }
                } ?? pairs.first
                guard let backDevice = pair?.first(where: { $0.position == .back }),
                      let frontDevice = pair?.first(where: { $0.position == .front }) else {
                    throw CameraError.multiCamUnavailable
                }
                try self.configureMultiCamFormat(for: backDevice)
                try self.configureMultiCamFormat(for: frontDevice)
                let backInput = try AVCaptureDeviceInput(device: backDevice)
                let frontInput = try AVCaptureDeviceInput(device: frontDevice)
                let backOutput = AVCaptureVideoDataOutput(), frontOutput = AVCaptureVideoDataOutput()
                let audioOutput = AVCaptureAudioDataOutput()
                backOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                frontOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                backOutput.alwaysDiscardsLateVideoFrames = true; frontOutput.alwaysDiscardsLateVideoFrames = true
                self.multiSession.beginConfiguration()
                self.multiSession.inputs.forEach(self.multiSession.removeInput)
                self.multiSession.outputs.forEach(self.multiSession.removeOutput)
                guard self.multiSession.canAddInput(backInput), self.multiSession.canAddInput(frontInput) else {
                    self.multiSession.commitConfiguration(); throw CameraError.configurationFailed
                }
                self.multiSession.addInputWithNoConnections(backInput); self.multiSession.addInputWithNoConnections(frontInput)
                guard self.multiSession.canAddOutput(backOutput), self.multiSession.canAddOutput(frontOutput) else {
                    self.multiSession.commitConfiguration(); throw CameraError.configurationFailed
                }
                self.multiSession.addOutputWithNoConnections(backOutput); self.multiSession.addOutputWithNoConnections(frontOutput)
                guard let backPort = backInput.ports.first(where: { $0.mediaType == .video }),
                      let frontPort = frontInput.ports.first(where: { $0.mediaType == .video }) else {
                    self.multiSession.commitConfiguration(); throw CameraError.configurationFailed
                }
                let backConnection = AVCaptureConnection(inputPorts: [backPort], output: backOutput)
                let frontConnection = AVCaptureConnection(inputPorts: [frontPort], output: frontOutput)
                guard self.multiSession.canAddConnection(backConnection), self.multiSession.canAddConnection(frontConnection) else {
                    self.multiSession.commitConfiguration(); throw CameraError.configurationFailed
                }
                self.multiSession.addConnection(backConnection); self.multiSession.addConnection(frontConnection)
                for connection in [backConnection, frontConnection] {
                    if connection.isVideoMirroringSupported {
                        connection.automaticallyAdjustsVideoMirroring = false
                        connection.isVideoMirrored = false
                    }
                }
                if let mic = AVCaptureDevice.default(for: .audio), let micInput = try? AVCaptureDeviceInput(device: mic),
                   self.multiSession.canAddInput(micInput) {
                    self.multiSession.addInputWithNoConnections(micInput)
                    if self.multiSession.canAddOutput(audioOutput) {
                        self.multiSession.addOutputWithNoConnections(audioOutput)
                        if let port = micInput.ports.first(where: { $0.mediaType == .audio }) {
                            let connection = AVCaptureConnection(inputPorts: [port], output: audioOutput)
                            if self.multiSession.canAddConnection(connection) { self.multiSession.addConnection(connection) }
                        }
                    }
                }
                self.multiSession.commitConfiguration()
                for connection in [backConnection, frontConnection] {
                    if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
                }
                let backMinimum: CGFloat = backDevice.deviceType == .builtInUltraWideCamera ? 0.5 : 1
                let backLimit = min(5, backMinimum * backDevice.maxAvailableVideoZoomFactor / backDevice.minAvailableVideoZoomFactor)
                let backZoom = min(1, backLimit)
                try backDevice.lockForConfiguration()
                backDevice.videoZoomFactor = min(backDevice.minAvailableVideoZoomFactor * backZoom / backMinimum, backDevice.maxAvailableVideoZoomFactor)
                backDevice.unlockForConfiguration()
                self.setWidestZoom(on: frontDevice)
                self.backInput = backInput; self.frontInput = frontInput
                self.backVideoOutput = backOutput; self.frontVideoOutput = frontOutput; self.audioOutput = audioOutput
                self.connectPreviewLayersIfPossible()
                self.multiSession.startRunning()
                guard self.multiSession.isRunning else { throw CameraError.configurationFailed }
                let limits: [CameraSide: CGFloat] = [
                    .back: backLimit,
                    .front: min(5, frontDevice.maxAvailableVideoZoomFactor / frontDevice.minAvailableVideoZoomFactor)
                ]
                Task { @MainActor in
                    guard self.videoPreparationID == preparationID else { return }
                    self.captureRotations = [
                        .back: AVCaptureDevice.RotationCoordinator(device: backDevice, previewLayer: nil),
                        .front: AVCaptureDevice.RotationCoordinator(device: frontDevice, previewLayer: nil)
                    ]
                    self.videoZoom = [.back: backZoom, .front: 1]
                    self.videoMinimumZoom = [.back: backMinimum, .front: 1]
                    self.videoZoomLimits = limits
                    self.isVideoReady = true
                }
            } catch {
                Task { @MainActor in
                    guard self.videoPreparationID == preparationID else { return }
                    self.isVideoReady = false
                    self.videoSetupFailed = true
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func configureMultiCamFormat(for device: AVCaptureDevice) throws {
        let candidates = device.formats.compactMap { format -> (AVCaptureDevice.Format, Int32, Int32)? in
            guard format.isMultiCamSupported else { return nil }
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard format.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }) else {
                return nil
            }
            return (format, dimensions.width, dimensions.height)
        }
        let preferred = candidates.min { lhs, rhs in
            let targetArea: Int32 = 640 * 480
            let lhsDistance = abs(lhs.1 * lhs.2 - targetArea)
            let rhsDistance = abs(rhs.1 * rhs.2 - targetArea)
            return lhsDistance < rhsDistance
        }
        guard let preferred else { throw CameraError.configurationFailed }
        try device.lockForConfiguration()
        device.activeFormat = preferred.0
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
        device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
        device.unlockForConfiguration()
    }

    private func photoDevice(for side: CameraSide) throws -> AVCaptureDevice {
        let types: [AVCaptureDevice.DeviceType] = side == .front
            ? [.builtInTrueDepthCamera, .builtInWideAngleCamera]
            : [.builtInTripleCamera, .builtInDualWideCamera, .builtInUltraWideCamera, .builtInWideAngleCamera]
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: side.position).devices
        guard let device = devices.first else { throw CameraError.cameraUnavailable }
        return device
    }

    private func setWidestZoom(on device: AVCaptureDevice) {
        do { try device.lockForConfiguration(); device.videoZoomFactor = device.minAvailableVideoZoomFactor; device.unlockForConfiguration() }
        catch {}
    }

    private func setInitialPhotoZoom(on device: AVCaptureDevice, side: CameraSide) {
        let oneX = side == .back
            ? device.virtualDeviceSwitchOverVideoZoomFactors.first.map { CGFloat(truncating: $0) } ?? 1
            : device.minAvailableVideoZoomFactor
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = min(max(oneX, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            device.unlockForConfiguration()
        } catch {}
    }

    private func updateZoomRange(device: AVCaptureDevice?, side: CameraSide) {
        guard let device else { return }
        rearOneXZoom = side == .back
            ? device.virtualDeviceSwitchOverVideoZoomFactors.first.map { CGFloat(truncating: $0) } ?? 1
            : 1
        minimumZoom = device.minAvailableVideoZoomFactor
        maximumZoom = min(device.maxAvailableVideoZoomFactor, rearOneXZoom * 5)
        zoomFactor = min(max(side == .back ? rearOneXZoom : minimumZoom, minimumZoom), maximumZoom)
        zoomAtGestureStart = zoomFactor
    }

    private func beginCountdown() {
        countdown = 2
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in if self?.isBusy == true { self?.countdown = 1 } }
    }

    private nonisolated func finishWithError(_ error: Error) {
        Task { @MainActor in
            self.countdown = 0
            self.isBusy = false
            self.waitingImage = nil
            self.errorMessage = error.localizedDescription
        }
    }
}

private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    let side: CameraSide
    let willCapture: () -> Void
    let completion: (Result<CapturedPhoto, Error>) -> Void
    init(side: CameraSide, willCapture: @escaping () -> Void, completion: @escaping (Result<CapturedPhoto, Error>) -> Void) {
        self.side = side
        self.willCapture = willCapture
        self.completion = completion
    }
    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        willCapture()
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error { completion(.failure(error)); return }
        guard let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else {
            completion(.failure(CameraError.captureFailed)); return
        }
        completion(.success(CapturedPhoto(side: side, image: side == .front ? image.horizontallyMirroredUpright : image)))
    }
}

private final class SilentFrameDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let side: CameraSide
    let completion: (Result<CapturedPhoto, Error>) -> Void
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var delivered = false

    init(side: CameraSide, completion: @escaping (Result<CapturedPhoto, Error>) -> Void) {
        self.side = side
        self.completion = completion
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !delivered else { return }
        delivered = true
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            completion(.failure(CameraError.captureFailed))
            return
        }
        var ciImage = CIImage(cvPixelBuffer: buffer)
        if ciImage.extent.width > ciImage.extent.height {
            ciImage = ciImage.oriented(.left)
        }
        let normalizedImage = ciImage.transformed(by: CGAffineTransform(
            translationX: -ciImage.extent.minX,
            y: -ciImage.extent.minY
        ))
        guard let cgImage = context.createCGImage(normalizedImage, from: normalizedImage.extent) else {
            completion(.failure(CameraError.captureFailed))
            return
        }
        let image = UIImage(cgImage: cgImage, scale: 1, orientation: .up)
        let finalImage = side == .front ? image.horizontallyMirroredUpright : image
        completion(.success(CapturedPhoto(side: side, image: finalImage)))
    }
}

private extension UIImage {
    var horizontallyMirroredUpright: UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            let context = rendererContext.cgContext
            context.translateBy(x: size.width, y: 0)
            context.scaleBy(x: -1, y: 1)
            draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewUIView { let view = PreviewUIView(); view.previewLayer.session = session; return view }
    func updateUIView(_ view: PreviewUIView, context: Context) { view.previewLayer.session = session }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    override init(frame: CGRect) { super.init(frame: frame); previewLayer.videoGravity = .resizeAspectFill }
    required init?(coder: NSCoder) { fatalError() }
}

struct MultiCameraPreview: UIViewRepresentable {
    let controller: CameraController
    let primary: CameraSide
    func makeUIView(context: Context) -> MultiPreviewUIView {
        let view = MultiPreviewUIView(session: controller.multiSession)
        view.primary = primary
        controller.attachPreviewLayers(back: view.backLayer, front: view.frontLayer)
        return view
    }
    func updateUIView(_ view: MultiPreviewUIView, context: Context) {
        view.primary = primary
    }
}

final class MultiPreviewUIView: UIView {
    let backLayer: AVCaptureVideoPreviewLayer
    let frontLayer: AVCaptureVideoPreviewLayer
    var primary: CameraSide = .back {
        didSet { if primary != oldValue { setNeedsLayout() } }
    }
    init(session: AVCaptureSession) {
        backLayer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: session)
        frontLayer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: session)
        super.init(frame: .zero)
        backLayer.videoGravity = .resizeAspectFill; frontLayer.videoGravity = .resizeAspectFill
        frontLayer.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        layer.addSublayer(backLayer); layer.addSublayer(frontLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        let main = primary == .front ? frontLayer : backLayer
        let inset = primary == .front ? backLayer : frontLayer
        let scale = bounds.width / CaptureAspectRatio.standard.canvasSize.width
        let insetFrame = CGRect(x: 38 * scale, y: 38 * scale, width: 335 * scale, height: 447 * scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        main.bounds = CGRect(origin: .zero, size: bounds.size)
        main.position = CGPoint(x: bounds.midX, y: bounds.midY)
        main.zPosition = 0
        main.cornerRadius = 0
        main.borderWidth = 0
        inset.bounds = CGRect(origin: .zero, size: insetFrame.size)
        inset.position = CGPoint(x: insetFrame.midX, y: insetFrame.midY)
        inset.zPosition = 1
        inset.cornerRadius = 44 * scale
        inset.masksToBounds = true
        inset.borderColor = UIColor.black.cgColor
        inset.borderWidth = 9 * scale
        CATransaction.commit()
    }
}

private final class MultiCamRecorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    static let maximumDuration = CMTime(seconds: 60, preferredTimescale: 600)
    let aspectRatio: CaptureAspectRatio
    private let outputURL: URL, queue: DispatchQueue
    private let primary: CameraSide
    private let backAngle: CGFloat
    private let frontAngle: CGFloat
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var writer: AVAssetWriter?, videoInput: AVAssetWriterInput?, audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?, latestInset: CIImage?, startTime: CMTime?
    private var reachedDurationLimit = false
    private var recordingError: Error?
    private var acceptingSamples = false
    private weak var backOutput: AVCaptureVideoDataOutput?, frontOutput: AVCaptureVideoDataOutput?, audioOutput: AVCaptureAudioDataOutput?

    init(outputURL: URL, callbackQueue: DispatchQueue, primary: CameraSide, aspectRatio: CaptureAspectRatio,
         backAngle: CGFloat, frontAngle: CGFloat) {
        self.outputURL = outputURL
        self.queue = callbackQueue
        self.primary = primary
        self.aspectRatio = aspectRatio
        self.backAngle = backAngle
        self.frontAngle = frontAngle
    }
    func identify(back: AVCaptureVideoDataOutput?, front: AVCaptureVideoDataOutput?, audio: AVCaptureAudioDataOutput?) {
        backOutput = back; frontOutput = front; audioOutput = audio
    }
    func start() { queue.async { self.acceptingSamples = true } }
    func stop(completion: @escaping (Result<URL, Error>) -> Void) {
        queue.async {
            self.acceptingSamples = false
            guard let writer = self.writer, writer.status == .writing else {
                try? FileManager.default.removeItem(at: self.outputURL)
                completion(.failure(self.recordingError ?? self.writer?.error ?? CameraError.recordingFailed))
                return
            }
            if self.reachedDurationLimit, let startTime = self.startTime {
                writer.endSession(atSourceTime: startTime + Self.maximumDuration)
            }
            self.videoInput?.markAsFinished(); self.audioInput?.markAsFinished()
            writer.finishWriting {
                if writer.status == .completed {
                    completion(.success(self.outputURL))
                } else {
                    try? FileManager.default.removeItem(at: self.outputURL)
                    completion(.failure(writer.error ?? CameraError.recordingFailed))
                }
            }
        }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard acceptingSamples else { return }
        let mainOutput = primary == .front ? frontOutput : backOutput
        let insetOutput = primary == .front ? backOutput : frontOutput
        if output === audioOutput {
            appendAudio(sampleBuffer)
            return
        }
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var image = CIImage(cvPixelBuffer: buffer)
        let isFront = output === frontOutput
        // AVFoundation uses clockwise angles. Core Image uses a y-up coordinate system.
        let remainingAngle = (isFront ? frontAngle : backAngle) - connection.videoRotationAngle
        image = image.transformed(by: CGAffineTransform(rotationAngle: -remainingAngle * .pi / 180))
        if isFront { image = image.oriented(.upMirrored) }
        if output === insetOutput {
            latestInset = image
        } else if output === mainOutput, let latestInset {
            appendVideo(image, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer), inset: latestInset)
        }
    }

    private func configureWriter(at time: CMTime) throws {
        try? FileManager.default.removeItem(at: outputURL)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        let width = Int(aspectRatio.canvasSize.width)
        let height = Int(aspectRatio.canvasSize.height)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        let attributes: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                         kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: attributes)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1, AVSampleRateKey: 44_100, AVEncoderBitRateKey: 96_000
        ])
        audioInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else { throw CameraError.recordingFailed }
        writer.add(videoInput); writer.add(audioInput)
        guard writer.startWriting() else { throw writer.error ?? CameraError.recordingFailed }
        writer.startSession(atSourceTime: time)
        self.writer = writer; self.videoInput = videoInput; self.audioInput = audioInput
        self.adaptor = adaptor; self.startTime = time
    }

    private func appendVideo(_ image: CIImage, at time: CMTime, inset: CIImage) {
        if let startTime {
            let deadline = startTime + Self.maximumDuration
            if time + CMTime(value: 1, timescale: 30) >= deadline {
                reachedDurationLimit = true
            }
            guard time < deadline else { return }
        }
        if writer == nil {
            do { try configureWriter(at: time) }
            catch {
                recordingError = error
                acceptingSamples = false
                return
            }
        }
        guard let videoInput, videoInput.isReadyForMoreMediaData,
              let pool = adaptor?.pixelBufferPool else { return }
        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess, let destination else { return }
        let canvas = CGRect(origin: .zero, size: aspectRatio.canvasSize)
        let mainImage = aspectFill(image, in: canvas)
        let pipRect = CGRect(x: 38, y: canvas.height - 38 - 447, width: 335, height: 447)
        let borderMask = roundedMask(in: pipRect, radius: 44)
        let blackCard = CIImage(color: .black).cropped(to: pipRect)
            .applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: mainImage, kCIInputMaskImageKey: borderMask])
        let innerRect = pipRect.insetBy(dx: 9, dy: 9)
        let innerMask = roundedMask(in: innerRect, radius: 35)
        let composite = aspectFill(inset, in: innerRect)
            .applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: blackCard, kCIInputMaskImageKey: innerMask])
        context.render(composite, to: destination, bounds: canvas, colorSpace: CGColorSpaceCreateDeviceRGB())
        adaptor?.append(destination, withPresentationTime: time)
    }

    private func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard let writer, writer.status == .writing, let startTime,
              time >= startTime, time < startTime + Self.maximumDuration,
              time + CMSampleBufferGetDuration(sampleBuffer) <= startTime + Self.maximumDuration,
              let audioInput, audioInput.isReadyForMoreMediaData else { return }
        audioInput.append(sampleBuffer)
    }

    private func aspectFill(_ image: CIImage, in target: CGRect) -> CIImage {
        let normalized = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let scale = max(target.width / normalized.extent.width, target.height / normalized.extent.height)
        let scaled = normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return scaled.transformed(by: CGAffineTransform(
            translationX: target.minX + (target.width - scaled.extent.width) / 2,
            y: target.minY + (target.height - scaled.extent.height) / 2
        )).cropped(to: target)
    }

    private func roundedMask(in rect: CGRect, radius: CGFloat) -> CIImage {
        CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: rect),
            "inputRadius": radius,
            "inputColor": CIColor.white
        ])?.outputImage?.cropped(to: rect) ?? CIImage(color: .white).cropped(to: rect)
    }
}
