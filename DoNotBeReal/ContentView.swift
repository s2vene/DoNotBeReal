import SwiftUI
import AVKit

struct ContentView: View {
    @StateObject private var camera = CameraController()
    @State private var mode: CaptureMode = .photo
    @State private var firstCamera: CameraSide = .front
    @State private var videoPrimary: CameraSide = .back
    @GestureState private var isMagnifying = false
    @State private var videoPinchStart: CGFloat?
    @State private var result: CaptureResult?
    @AppStorage("photoAspectRatio") private var photoAspectRatio: CaptureAspectRatio = .standard
    @AppStorage("videoAspectRatio") private var videoAspectRatio: CaptureAspectRatio = .standard
    private let isPreview: Bool

    init(isPreview: Bool = false) {
        self.isPreview = isPreview
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Group {
                    if isPreview { CameraPreviewPlaceholder() }
                    else if mode == .video { MultiCameraPreview(controller: camera, primary: videoPrimary) }
                    else { CameraPreview(session: camera.photoSession) }
                }
                .aspectRatio((mode == .photo ? photoAspectRatio : videoAspectRatio).value, contentMode: .fit)
                .overlay(alignment: .top) { statusOverlay }
                .overlay { waitingOverlay }
                .overlay {
                    if camera.frontFlashVisible, mode == .photo {
                        Color.white.allowsHitTesting(false)
                    }
                }
                .overlay {
                    if camera.shutterFlashVisible, mode == .photo {
                        Color.black.opacity(0.62).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) { cameraControlsOverlay }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .gesture(zoomGesture)
                controls
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .preferredColorScheme(.dark)
        .task {
            guard !isPreview else { return }
            await camera.prepare(for: .photo, side: .front)
        }
        .onChange(of: mode) { _, value in
            guard !isPreview else { return }
            camera.changeMode(to: value, side: firstCamera)
        }
        .onChange(of: firstCamera) { _, value in
            if !isPreview, mode == .photo { camera.selectCamera(value) }
        }
        .onChange(of: isMagnifying) { _, active in
            if !active { videoPinchStart = nil }
        }
        .onReceive(camera.$result.compactMap { $0 }) { value in result = value; camera.result = nil }
        .fullScreenCover(item: $result) { ResultView(result: $0) }
        .alert("카메라를 사용할 수 없어요", isPresented: Binding(
            get: { camera.errorMessage != nil }, set: { if !$0 { camera.errorMessage = nil } }
        )) { Button("확인", role: .cancel) {} } message: {
            Text(camera.errorMessage ?? "알 수 없는 오류가 발생했습니다.")
        }
    }

    private var header: some View {
        HStack {
            Text("BeFake.").font(.title2.bold())
            Spacer()
            if mode == .video, camera.isRecording {
                Label(camera.recordingTime.clockText, systemImage: "record.circle.fill")
                    .font(.system(.body, design: .monospaced).weight(.semibold)).foregroundStyle(.red)
            }
            aspectRatioMenu
        }.padding(.vertical, 14)
    }

    private var aspectRatioMenu: some View {
        let selection = mode == .photo ? $photoAspectRatio : $videoAspectRatio
        let title = mode == .photo ? "사진 비율" : "동영상 비율"
        let isLocked = camera.isBusy || camera.isRecording
        return Menu {
            Picker(title, selection: selection) {
                ForEach(CaptureAspectRatio.allCases) { aspectRatio in
                    Text(aspectRatio == .story ? "9:16 (스토리)" : "3:4 (기본)")
                        .tag(aspectRatio)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(selection.wrappedValue.rawValue).monospacedDigit()
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(alignment: .center) {
                Capsule().fill(.white.opacity(0.14)).frame(height: 32)
            }
        }
        .disabled(isLocked)
        .opacity(isLocked ? 0.45 : 1)
        .accessibilityLabel(title)
        .accessibilityValue(selection.wrappedValue.rawValue)
    }

    private var cameraControlsOverlay: some View {
        ZStack {
            HStack {
                if mode == .photo { flashButton }
                Spacer()
                cameraSwitchButton
            }
            if (mode == .video && camera.isVideoReady) || (mode == .photo && firstCamera == .back) {
                zoomButton
            }
        }
        .padding(16)
    }

    private var flashButton: some View {
        Button {
            camera.flashEnabled.toggle()
        } label: {
            Image(systemName: camera.flashEnabled ? "bolt.fill" : "bolt.slash.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(camera.flashEnabled ? .yellow : .white)
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.5), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(camera.isBusy || mode != .photo)
        .opacity(camera.isBusy || mode != .photo ? 0.45 : 1)
        .accessibilityLabel(camera.flashEnabled ? "플래시 끄기" : "플래시 켜기")
    }

    private var zoomButton: some View {
        let zoom = mode == .video ? camera.videoZoom[videoPrimary, default: 1] : camera.displayedZoomFactor
        let hasUltraWide = mode == .photo || camera.videoMinimumZoom[videoPrimary, default: 1] < 1
        return Button {
            if mode == .video { camera.toggleVideoZoom(side: videoPrimary) }
            else { camera.toggleRearZoom() }
        } label: {
            Text(zoom.zoomText)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .monospacedDigit()
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.5), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(camera.isBusy)
        .accessibilityLabel("현재 확대 배율 \(zoom.zoomText)")
        .accessibilityHint(hasUltraWide ? "두 번 탭하여 0.5배와 1배를 전환합니다" : "두 번 탭하여 확대 배율을 전환합니다")
    }

    private var cameraSwitchButton: some View {
        Button {
            if mode == .photo { firstCamera = firstCamera.opposite }
            else { videoPrimary = videoPrimary.opposite }
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.5), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(camera.isBusy || camera.isRecording)
        .opacity(camera.isBusy || camera.isRecording ? 0.45 : 1)
        .accessibilityLabel(mode == .photo ? "\(firstCamera.opposite.title) 카메라로 전환" : "\(videoPrimary.opposite.title) 카메라를 크게 표시")
    }

    @ViewBuilder private var statusOverlay: some View {
        if mode == .video, !camera.isVideoReady {
            Text(!camera.multiCamSupported ? "이 기기는 동시 촬영을 지원하지 않아요" :
                    (camera.videoSetupFailed ? "사진 모드로 돌아가 다시 시도해 주세요" : "카메라 준비 중…"))
                .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.6), in: Capsule()).padding(.top, 16)
        }
    }

    @ViewBuilder private var waitingOverlay: some View {
        if let image = camera.waitingImage, mode == .photo {
            ZStack {
                GeometryReader { geometry in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }

                Color.black.opacity(0.5)

                VStack(spacing: 14) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.15)
                    Text("스마일😄")
                        .font(.headline)
                        .foregroundStyle(.white)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private var controls: some View {
        VStack(spacing: 24) {
            Picker("촬영 모드", selection: $mode) {
                ForEach(CaptureMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 210)
            .disabled(camera.isBusy || camera.isRecording || (!isPreview && !camera.isCameraAuthorized))

            Button {
                if mode == .photo { camera.capturePair(startingWith: firstCamera, aspectRatio: photoAspectRatio) }
                else if camera.isRecording { camera.stopRecording() }
                else { camera.startRecording(primary: videoPrimary, aspectRatio: videoAspectRatio) }
            } label: {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 78, height: 78)
                    if mode == .video, camera.isRecording {
                        RoundedRectangle(cornerRadius: 7).fill(.red).frame(width: 32, height: 32)
                    } else {
                        Circle().fill(mode == .video ? .red : .white).frame(width: 64, height: 64)
                    }
                }
            }
            .disabled(camera.isBusy || !camera.isCameraAuthorized || (mode == .video && !camera.isVideoReady))
            .opacity(camera.isBusy ? 0.5 : 1)
            .accessibilityLabel(mode == .photo ? "사진 촬영" : (camera.isRecording ? "녹화 중지" : "녹화 시작"))
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .updating($isMagnifying) { _, active, _ in active = true }
            .onChanged { value in
                guard !camera.isBusy else { return }
                if mode == .video, camera.isVideoReady {
                    let start = videoPinchStart ?? camera.videoZoom[videoPrimary, default: 1]
                    videoPinchStart = start
                    camera.setVideoZoom(start * value.magnification, side: videoPrimary)
                } else if mode == .photo, firstCamera == .back {
                    camera.setZoom(camera.zoomAtGestureStart * value.magnification)
                }
            }
            .onEnded { _ in camera.finishZoomGesture() }
    }
}

private struct CameraPreviewPlaceholder: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.16, green: 0.18, blue: 0.22), Color(red: 0.04, green: 0.05, blue: 0.07)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 12) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 42, weight: .medium))
                Text("카메라 미리보기")
                    .font(.headline)
            }
            .foregroundStyle(.white.opacity(0.72))
        }
    }
}

private struct ResultView: View {
    let result: CaptureResult
    @Environment(\.dismiss) private var dismiss
    @State private var showShare = false
    @State private var message: String?
    @State private var primaryIndex = 0
    @State private var pipCorner: PiPCorner = .topLeading
    @State private var isSharingToInstagram = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                Group {
                    switch result.kind {
                    case .photos(let photos, let aspectRatio):
                        PhotoPairView(photos: photos, aspectRatio: aspectRatio, primaryIndex: $primaryIndex, pipCorner: $pipCorner)
                    case .video(let url, let aspectRatio):
                        LoopingVideoView(url: url, aspectRatio: aspectRatio)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .navigationTitle("촬영 결과").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button {
                    shareToInstagram()
                } label: {
                    if isSharingToInstagram {
                        ProgressView()
                            .tint(.black)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    } else {
                        Label(instagramStoryTitle, systemImage: "camera")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .disabled(isSharingToInstagram)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("다시 찍기") { dismiss() } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { save() } label: { Image(systemName: "square.and.arrow.down") }
                    Button { showShare = true } label: { Image(systemName: "square.and.arrow.up") }
                }
            }
            .sheet(isPresented: $showShare) {
                ShareSheet(items: result.shareItems(primaryIndex: primaryIndex, corner: pipCorner))
            }
            .alert("알림", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("확인", role: .cancel) {}
            } message: { Text(message ?? "") }
        }.preferredColorScheme(.dark)
    }

    private var instagramStoryTitle: String {
        if case .video = result.kind { return "Instagram 스토리 · 최대 20초" }
        return "Instagram 스토리"
    }

    private func shareToInstagram() {
        isSharingToInstagram = true
        Task {
            defer { isSharingToInstagram = false }
            message = await result.shareToInstagramStory(primaryIndex: primaryIndex, corner: pipCorner)
        }
    }

    private func save() {
        Task {
            do {
                try await result.saveToPhotoLibrary(primaryIndex: primaryIndex, corner: pipCorner)
                message = "사진 앱에 저장했습니다."
            }
            catch { message = error.localizedDescription }
        }
    }
}

private struct LoopingVideoView: View {
    let url: URL
    let aspectRatio: CaptureAspectRatio
    @State private var player = AVQueuePlayer()
    @State private var looper: AVPlayerLooper?

    var body: some View {
        VideoPlayer(player: player)
            .aspectRatio(aspectRatio.value, contentMode: .fit)
            .onAppear {
                if looper == nil {
                    looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
                }
                player.play()
            }
            .onDisappear { player.pause() }
    }
}

private struct PhotoPairView: View {
    let photos: [CapturedPhoto]
    let aspectRatio: CaptureAspectRatio
    @Binding var primaryIndex: Int
    @Binding var pipCorner: PiPCorner
    @GestureState private var dragOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if photos.indices.contains(primaryIndex) {
                    Image(uiImage: photos[primaryIndex].image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }

                if photos.count > 1 {
                    let secondaryIndex = primaryIndex == 0 ? 1 : 0
                    let pipWidth = geometry.size.width * 0.31
                    let pipSize = CGSize(width: pipWidth, height: pipWidth * 4 / 3)
                    let origin = pipOrigin(container: geometry.size, pip: pipSize)
                    Image(uiImage: photos[secondaryIndex].image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: pipSize.width, height: pipSize.height)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(.black, lineWidth: 3)
                        }
                        .contentShape(Rectangle())
                        .position(
                            x: origin.x + pipSize.width / 2 + dragOffset.width,
                            y: origin.y + pipSize.height / 2 + dragOffset.height
                        )
                        .onTapGesture { primaryIndex = secondaryIndex }
                        .gesture(
                            DragGesture(minimumDistance: 6)
                                .updating($dragOffset) { value, state, _ in state = value.translation }
                                .onEnded { value in
                                    let center = CGPoint(
                                        x: origin.x + pipSize.width / 2 + value.translation.width,
                                        y: origin.y + pipSize.height / 2 + value.translation.height
                                    )
                                    let trailing = center.x >= geometry.size.width / 2
                                    let bottom = center.y >= geometry.size.height / 2
                                    withAnimation(.snappy(duration: 0.22)) {
                                        pipCorner = switch (trailing, bottom) {
                                        case (false, false): .topLeading
                                        case (true, false): .topTrailing
                                        case (false, true): .bottomLeading
                                        case (true, true): .bottomTrailing
                                        }
                                    }
                                }
                        )
                }
            }
        }
        .aspectRatio(aspectRatio.value, contentMode: .fit)
    }

    private func pipOrigin(container: CGSize, pip: CGSize) -> CGPoint {
        let margin: CGFloat = 14
        return CGPoint(
            x: pipCorner.isTrailing ? container.width - margin - pip.width : margin,
            y: pipCorner.isBottom ? container.height - margin - pip.height : margin
        )
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private extension Double { var clockText: String { String(format: "%01d:%02d", Int(self) / 60, Int(self) % 60) } }
private extension CGFloat {
    var zoomText: String {
        abs(self.rounded() - self) < 0.05 ? String(format: "%.0fx", self) : String(format: "%.1fx", self)
    }
}

#Preview("촬영 화면") {
    ContentView(isPreview: true)
}
