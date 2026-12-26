import AVFoundation
import AVKit
import AetherEngine
import Combine
import ComposeApp
import Foundation
import UIKit

let playerSceneDidActivateNotification = Notification.Name("NuvioPlayerSceneDidActivate")
// Consumed on the Kotlin side to keep the screen brightness scoped to the inline player.
let playerPictureInPictureDidStartNotification = Notification.Name("NuvioPlayerPictureInPictureDidStart")
let playerPictureInPictureDidStopNotification = Notification.Name("NuvioPlayerPictureInPictureDidStop")

// MARK: - Thread-safe bridge snapshot (read from Kotlin polling threads)

struct AetherBridgeTrack: Equatable {
    let index: Int
    let id: Int
    let title: String
    let lang: String
    let codec: String
    let selected: Bool
    let isExternal: Bool
}

struct AetherBridgeChapter: Equatable {
    let startSeconds: Double
    let title: String
}

struct AetherBridgeStateSnapshot {
    var isLoading: Bool = true
    var isOpening: Bool = true
    var isPlaying: Bool = false
    var isEnded: Bool = false
    var durationMs: Int64 = 0
    var positionMs: Int64 = 0
    var bufferedMs: Int64 = 0
    var playbackSpeed: Float = 1.0
    var volume: Float = 1.0
    var videoWidth: Int = 0
    var videoHeight: Int = 0
    var errorMessage: String = ""
    var mediaInfoJson: String = "{}"
    var networkSpeedBytesPerSecond: Int64 = -1
    var tracksGeneration: Int64 = 0
    var audioTracks: [AetherBridgeTrack] = []
    var subtitleTracks: [AetherBridgeTrack] = []
    var chapters: [AetherBridgeChapter] = []
    var properties: [String: String] = [:]
    var keepsPlaybackInBackground: Bool = false
    var isPictureInPictureSupported: Bool = false
}

// MARK: - Player Bridge Implementation (Kotlin NuvioPlayerBridge conformance)

final class AetherPlayerBridgeImpl: NSObject, NuvioPlayerBridge {

    private let stateLock = NSLock()
    private var snapshot = AetherBridgeStateSnapshot()

    private var playerVC: AetherPlayerViewController?
    private var hostVC: PlayerHostViewController?

    private var keyboardShortcutsEnabled = true
    private var keyboardShortcutHandler: ((String) -> Void)?
    private var systemControlHandler: PlayerSystemControlHandler?
    private var subtitleTextHandler: SubtitleTextHandler?

    private func updateSnapshot(_ mutate: (inout AetherBridgeStateSnapshot) -> Void) {
        stateLock.lock()
        mutate(&snapshot)
        stateLock.unlock()
    }

    private func readSnapshot<T>(_ read: (AetherBridgeStateSnapshot) -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return read(snapshot)
    }

    private func runOnMain(_ block: @escaping @MainActor (AetherPlayerViewController) -> Void) {
        let perform: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            let vc = self.ensurePlayerViewControllerOnMain()
            block(vc)
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { perform() }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { perform() }
            }
        }
    }

    private func runOnMainIfCreated(_ block: @escaping @MainActor (AetherPlayerViewController) -> Void) {
        let perform: @MainActor () -> Void = { [weak self] in
            guard let vc = self?.playerVC else { return }
            block(vc)
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { perform() }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { perform() }
            }
        }
    }

    @MainActor
    private func ensurePlayerViewControllerOnMain() -> AetherPlayerViewController {
        if let playerVC { return playerVC }
        let vc = AetherPlayerViewController { [weak self] updated in
            self?.updateSnapshot { $0 = updated }
        }
        vc.setKeyboardShortcutsEnabled(keyboardShortcutsEnabled)
        vc.setKeyboardShortcutHandler(keyboardShortcutHandler)
        vc.systemControlHandler = systemControlHandler
        vc.subtitleTextHandler = subtitleTextHandler
        self.playerVC = vc
        return vc
    }

    // MARK: - View Controller

    func createPlayerViewController() -> UIViewController {
        let makeHost: @MainActor () -> UIViewController = {
            if let hostVC = self.hostVC { return hostVC }
            let host = PlayerHostViewController(player: self.ensurePlayerViewControllerOnMain())
            self.hostVC = host
            return host
        }
        if Thread.isMainThread {
            return MainActor.assumeIsolated { makeHost() }
        } else {
            return DispatchQueue.main.sync {
                MainActor.assumeIsolated { makeHost() }
            }
        }
    }

    // MARK: - Loading

    func loadFile(url: String) {
        runOnMain { vc in
            vc.loadFile(url, audioUrl: nil, requestHeaders: [:], subtitles: [], lavfOptions: "")
        }
    }

    func setDemuxerLavfOptions(options: String) {
        runOnMain { vc in
            vc.demuxerLavfOptions = options
        }
    }

    func loadFileWithAudio(
        videoUrl: String,
        audioUrl: String?,
        headersJson: String?,
        subtitlesJson: String?,
        lavfOptions: String?
    ) {
        let headers = parseRequestHeaders(headersJson)
        let subtitles = parseSubtitles(subtitlesJson)
        let lavf = lavfOptions ?? ""
        runOnMain { vc in
            vc.loadFile(
                videoUrl,
                audioUrl: audioUrl,
                requestHeaders: headers,
                subtitles: subtitles,
                lavfOptions: lavf
            )
        }
    }

    // MARK: - Transport

    func play() {
        runOnMain { $0.playPlayback() }
    }

    func pause() {
        runOnMain { $0.pausePlayback() }
    }

    func seekTo(positionMs: Int64) {
        runOnMain { $0.seekToMs(positionMs) }
    }

    func seekBy(offsetMs: Int64) {
        runOnMain { $0.seekByMs(offsetMs) }
    }

    func retry() {
        runOnMain { $0.retryPlayback() }
    }

    func setPlaybackSpeed(speed: Float) {
        runOnMain { $0.setSpeed(speed) }
    }

    func getVolume() -> Float {
        readSnapshot { $0.volume }
    }

    func setVolume(volume: Float) {
        runOnMain { $0.setVolume(volume) }
    }

    func setMuted(muted: Bool) {
        runOnMain { $0.setMuted(muted) }
    }

    // MARK: - System Controls / PiP / Now Playing

    func setSystemControlHandler(handler: PlayerSystemControlHandler?) {
        systemControlHandler = handler
        runOnMainIfCreated { $0.systemControlHandler = handler }
    }

    func getKeepsPlaybackInBackground() -> Bool {
        readSnapshot { $0.keepsPlaybackInBackground }
    }

    func isPictureInPictureSupported() -> Bool {
        readSnapshot { $0.isPictureInPictureSupported }
    }

    func startPictureInPicture() {
        runOnMainIfCreated { $0.startPictureInPicture() }
    }

    func setVideoZoom(scale: Double) {
        runOnMain { $0.setVideoZoom(scale) }
    }

    func setExperimentalSinglePrimaryPictureInPictureEnabled(enabled: Bool) {
        // Handled natively by AetherEngine's PictureInPictureSession.
    }

    func updateNowPlayingMetadata(title: String, subtitle: String?, artworkUrl: String?) {
        runOnMain { vc in
            vc.updateNowPlayingMetadata(title: title, subtitle: subtitle, artworkUrl: artworkUrl)
        }
    }

    func clearNowPlayingInfo() {
        runOnMainIfCreated { $0.clearNowPlayingInfo() }
    }

    // MARK: - Video & Audio Output Configuration

    func configureVideoOutput(
        hardwareDecoder: String,
        targetColorspaceHint: Bool,
        toneMapping: String,
        hdrComputePeak: Bool,
        targetPrimaries: String,
        targetTransfer: String,
        extendedDynamicRange: Bool,
        deband: Bool,
        interpolation: Bool,
        brightness: Int32,
        contrast: Int32,
        saturation: Int32,
        gamma: Int32
    ) {
        runOnMain { vc in
            vc.configureVideoOutput(hardwareDecoder: hardwareDecoder)
        }
    }

    func configureAudioOutput(audioOutput: String) {
        // AetherEngine natively manages AVPlayer E-AC-3 Dolby Atmos / multichannel Spatial Audio output.
    }

    func setAnimeShaderPaths(paths: [String]) {
        // libmpv GLSL shaders are not used on AetherEngine; safely no-op.
    }

    func setMotionInterpolation(enabled: Bool) {
        // libmpv interpolation is not used on AetherEngine; safely no-op.
    }

    func setNightMode(enabled: Bool, filter: String, label: String) {
        runOnMain { vc in
            vc.setNightMode(enabled: enabled, filter: filter)
        }
    }

    func isNightModeSupported() -> Bool {
        true
    }

    func setEmbeddedPreviewMode(enabled: Bool) {
        runOnMain { $0.setEmbeddedPreviewMode(enabled) }
    }

    func setResizeMode(mode: Int32) {
        runOnMain { $0.setResize(Int(mode)) }
    }

    func syncVideoSurfaceLayout(width: Double, height: Double) {
        runOnMainIfCreated { $0.syncVideoSurfaceLayout(size: CGSize(width: width, height: height)) }
    }

    // MARK: - Tracks

    func getTracksGeneration() -> Int64 {
        readSnapshot { $0.tracksGeneration }
    }

    func getAudioTrackCount() -> Int32 {
        readSnapshot { Int32($0.audioTracks.count) }
    }

    func getAudioTrackIndex(at: Int32) -> Int32 {
        readSnapshot { snap in
            let i = Int(at)
            guard i >= 0, i < snap.audioTracks.count else { return 0 }
            return Int32(snap.audioTracks[i].index)
        }
    }

    func getAudioTrackId(at: Int32) -> String {
        readSnapshot { snap in
            let i = Int(at)
            guard i >= 0, i < snap.audioTracks.count else { return "0" }
            return "\(snap.audioTracks[i].id)"
        }
    }

    func getAudioTrackLabel(at: Int32) -> String {
        readSnapshot { snap in
            let i = Int(at)
            guard i >= 0, i < snap.audioTracks.count else { return "" }
            return snap.audioTracks[i].title
        }
    }

    func getAudioTrackLang(at: Int32) -> String {
        readSnapshot { snap in
            let i = Int(at)
            guard i >= 0, i < snap.audioTracks.count else { return "" }
            return snap.audioTracks[i].lang
        }
    }

    func isAudioTrackSelected(at: Int32) -> Bool {
        readSnapshot { snap in
            let i = Int(at)
            guard i >= 0, i < snap.audioTracks.count else { return false }
            return snap.audioTracks[i].selected
        }
    }

    func getSubtitleTrackCount() -> Int32 {
        readSnapshot { Int32($0.subtitleTracks.count) }
    }

    func getSubtitleTrackIndex(at: Int32) -> Int32 {
        readSnapshot { snap in
            let i = Int(at)
            guard i >= 0, i < snap.subtitleTracks.count else { return 0 }
            return Int32(snap.subtitleTracks[i].index)
        }
    }

    func getSubtitleTrackId(at: Int32) -> String {
        readSnapshot { snap in
            let i = Int(at)
            guard i >= 0, i < snap.subtitleTracks.count else { return "0" }
            return "\(snap.subtitleTracks[i].id)"
        }
    }

    func getSubtitleTrackLabel(at: Int32) -> String {
        readSnapshot { snap in
            let i = Int(at)
            guard i >= 0, i < snap.subtitleTracks.count else { return "" }
            return snap.subtitleTracks[i].title
        }
    }

    func getSubtitleTrackLang(at: Int32) -> String {
        readSnapshot { snap in
            let i = Int(at)
            guard i >= 0, i < snap.subtitleTracks.count else { return "" }
            return snap.subtitleTracks[i].lang
        }
    }

    func isSubtitleTrackSelected(at: Int32) -> Bool {
        readSnapshot { snap in
            let i = Int(at)
            guard i >= 0, i < snap.subtitleTracks.count else { return false }
            return snap.subtitleTracks[i].selected
        }
    }

    func getSubtitleTrackCodec(at: Int32) -> String {
        readSnapshot { snap in
            let i = Int(at)
            guard i >= 0, i < snap.subtitleTracks.count else { return "" }
            return snap.subtitleTracks[i].codec
        }
    }

    func selectAudioTrack(trackId: Int32) {
        runOnMain { $0.selectAudio(Int(trackId)) }
    }

    func applyAudioLanguagePreferences(languages: [String]) {
        runOnMain { $0.applyAudioLanguagePreferences(languages) }
    }

    func selectSubtitleTrack(trackId: Int32) {
        runOnMain { $0.selectSubtitle(Int(trackId)) }
    }

    func setSubtitleUrl(url: String) {
        runOnMain { $0.addSubtitleUrl(url) }
    }

    func replaceExternalSubtitle(replacedUrl: String, path: String) {
        runOnMain { $0.replaceExternalSubtitle(replacedUrl, path: path) }
    }

    func clearExternalSubtitle() {
        runOnMain { $0.removeExternalSubtitles() }
    }

    func clearExternalSubtitleAndSelect(trackId: Int32) {
        runOnMain { $0.removeExternalSubtitlesAndSelect(Int(trackId)) }
    }

    func setSubtitleDelayMs(delayMs: Int32) {
        runOnMain { $0.setSubtitleDelayMs(Int(delayMs)) }
    }

    func setSubtitleTextHandler(handler: SubtitleTextHandler?) {
        subtitleTextHandler = handler
        runOnMain { $0.subtitleTextHandler = handler }
    }

    func applySubtitleStyle(
        textColor: String,
        backgroundColor: String,
        outlineColor: String,
        outlineSize: Float,
        bold: Bool,
        fontSize: Float,
        subPos: Int32,
        stripSdh: Bool,
        styledOverlay: Bool,
        outlineBlur: Int32,
        customizeAss: Bool,
        assScale: Double
    ) {
        runOnMain { vc in
            vc.applySubtitleStyle(
                textColor: textColor,
                backgroundColor: backgroundColor,
                outlineColor: outlineColor,
                outlineSize: outlineSize,
                bold: bold,
                fontSize: fontSize,
                subPos: Int(subPos),
                stripSdh: stripSdh,
                styledOverlay: styledOverlay
            )
        }
    }

    // MARK: - Polled Playback State

    func getIsLoading() -> Bool { readSnapshot { $0.isLoading } }
    func getIsOpening() -> Bool { readSnapshot { $0.isOpening } }
    func getIsPlaying() -> Bool { readSnapshot { $0.isPlaying } }
    func getIsEnded() -> Bool { readSnapshot { $0.isEnded } }
    func getDurationMs() -> Int64 { readSnapshot { $0.durationMs } }
    func getPositionMs() -> Int64 { readSnapshot { $0.positionMs } }
    func networkSpeedBytesPerSecond() -> Int64 { readSnapshot { $0.networkSpeedBytesPerSecond } }
    func getBufferedMs() -> Int64 { readSnapshot { $0.bufferedMs } }
    func getPlaybackSpeed() -> Float { readSnapshot { $0.playbackSpeed } }
    func getVideoWidth() -> Int32 { readSnapshot { Int32($0.videoWidth) } }
    func getVideoHeight() -> Int32 { readSnapshot { Int32($0.videoHeight) } }
    func getErrorMessage() -> String { readSnapshot { $0.errorMessage } }
    func getMediaInfoJson() -> String { readSnapshot { $0.mediaInfoJson } }

    func getProperty(name: String) -> String {
        readSnapshot { snap in
            if let value = snap.properties[name] {
                return value
            }
            if name == "chapter-list/count" {
                return "\(snap.chapters.count)"
            }
            if name.hasPrefix("chapter-list/") {
                let parts = name.split(separator: "/")
                if parts.count == 3, let idx = Int(parts[1]), idx >= 0, idx < snap.chapters.count {
                    if parts[2] == "time" {
                        return "\(snap.chapters[idx].startSeconds)"
                    }
                    if parts[2] == "title" {
                        return snap.chapters[idx].title
                    }
                }
            }
            return ""
        }
    }

    // MARK: - Keyboard Shortcuts

    func setKeyboardShortcutsEnabled(enabled: Bool) {
        keyboardShortcutsEnabled = enabled
        runOnMainIfCreated { $0.setKeyboardShortcutsEnabled(enabled) }
    }

    func setKeyboardShortcutHandler(handler: ((String) -> Void)?) {
        keyboardShortcutHandler = handler
        runOnMainIfCreated { $0.setKeyboardShortcutHandler(handler) }
    }

    // MARK: - Teardown

    func releaseForExit() {
        let perform: @MainActor () -> Void = { [weak self] in
            guard let self, let playerVC = self.playerVC else { return }
            guard !playerVC.isPictureInPictureActive() else { return }
            InAppLogBridge.shared.info(tag: "Aether/iOS", message: "Releasing the player before leaving it")
            playerVC.systemControlHandler = nil
            playerVC.destroyPlayer()
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { perform() }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { perform() }
            }
        }
    }

    func destroy() {
        let perform: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.playerVC?.systemControlHandler = nil
            self.playerVC?.destroyPlayer()
            self.hostVC?.detachPlayer()
            self.hostVC = nil
            self.playerVC = nil
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { perform() }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { perform() }
            }
        }
    }

    // MARK: - JSON Parsing Helpers

    private func parseSubtitles(_ json: String?) -> [AetherPluginSubtitle] {
        guard
            let json,
            let data = json.data(using: .utf8),
            let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            return []
        }
        return raw.compactMap { dict in
            guard let url = dict["url"] as? String else { return nil }
            return AetherPluginSubtitle(
                url: url,
                language: dict["language"] as? String ?? "Unknown",
                name: dict["name"] as? String,
                headers: dict["headers"] as? [String: String]
            )
        }
    }

    private func parseRequestHeaders(_ headersJson: String?) -> [String: String] {
        guard
            let headersJson,
            !headersJson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let data = headersJson.data(using: .utf8),
            let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return [:]
        }
        var headers: [String: String] = [:]
        headers.reserveCapacity(raw.count)
        for (key, value) in raw {
            if let stringValue = value as? String {
                headers[key] = stringValue
            }
        }
        return headers
    }
}

struct AetherPluginSubtitle {
    let url: String
    let language: String
    let name: String?
    let headers: [String: String]?
}

// MARK: - AetherEngine Player View Controller

@MainActor
final class AetherPlayerViewController: UIViewController {

    private let onSnapshotUpdate: (AetherBridgeStateSnapshot) -> Void

    private var engine: AetherEngine?
    private let playerView = AetherPlayerView()
    private let subtitleOverlay = AetherSubtitleOverlayView()
    private var pipSession: PictureInPictureSession?
    private lazy var nowPlayingController = PlayerNowPlayingController(owner: self)

    private var cancellables: Set<AnyCancellable> = []
    private var loadTask: Task<Void, Never>?
    private var seekTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0

    private var isDestroyed = false
    private var isEmbeddedPreviewMode = false
    private var isParkedInPictureInPicture = false
    private var hasOpenedAnySource = false

    private var currentSourceUrl: String?
    private var currentAudioUrl: String?
    private var currentRequestHeaders: [String: String] = [:]
    private var currentSubtitles: [AetherPluginSubtitle] = []
    var demuxerLavfOptions: String = ""

    private var desiredPlaying: Bool = true
    private var currentSpeed: Float = 1.0
    private var savedUnmutedVolume: Float = 1.0
    private var isMutedState: Bool = false
    private var currentZoomScale: CGFloat = 1.0
    private var currentResizeMode: Int = 0
    private var preferredDecodePath: DecodePath = .automatic
    private var preferredAudioLanguages: [String] = ["en", "de"]
    private let preferredSubtitleLanguages: [String] = ["en", "de"]
    private var currentAudioShaping: AudioShaping = AudioShaping()

    private var subtitleDelaySeconds: Double = 0.0
    private var currentSubtitleStyle = AetherSubtitleStyle()
    private var lastReportedSubtitleText: String = ""
    private var pendingExternalSubtitleUrl: String?
    private var addedExternalTracksByUrl: [String: Int] = [:]
    private var externalTrackIds: Set<Int> = []
    private var pendingSeekSeconds: Double?

    private var tracksGeneration: Int64 = 0
    private var lastSnapshot = AetherBridgeStateSnapshot()

    var systemControlHandler: PlayerSystemControlHandler?
    var subtitleTextHandler: SubtitleTextHandler?

    private var keyboardShortcutsEnabled = true
    private var keyboardShortcutHandler: ((String) -> Void)?

    private var isVisibleForImmersiveUI = false
    private var hasInstalledLogBridge = false

    init(onSnapshotUpdate: @escaping (AetherBridgeStateSnapshot) -> Void) {
        self.onSnapshotUpdate = onSnapshotUpdate
        super.init(nibName: nil, bundle: nil)
        setupEngine()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
        seekTask?.cancel()
    }

    // MARK: - View Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true

        playerView.frame = view.bounds
        playerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(playerView)

        subtitleOverlay.frame = view.bounds
        subtitleOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(subtitleOverlay)

        engine?.bind(view: playerView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyVideoContainerLayout()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateImmersiveVisibility(visible: !isEmbeddedPreviewMode)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateImmersiveVisibility(visible: !isEmbeddedPreviewMode)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if !isParkedInPictureInPicture {
            updateImmersiveVisibility(visible: false)
        }
    }

    override var prefersStatusBarHidden: Bool { !isEmbeddedPreviewMode }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var prefersHomeIndicatorAutoHidden: Bool { !isEmbeddedPreviewMode }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        isEmbeddedPreviewMode ? [] : .all
    }

    private func updateImmersiveVisibility(visible: Bool) {
        guard isVisibleForImmersiveUI != visible else { return }
        isVisibleForImmersiveUI = visible
        if visible {
            SystemUI.shared.playerDidBecomeVisible(self)
        } else {
            SystemUI.shared.playerDidBecomeHidden(self)
        }
        NotificationCenter.default.post(
            name: nuvioPlayerImmersiveSystemUIVisibilityDidChange,
            object: nil,
            userInfo: [nuvioPlayerImmersiveSystemUIVisibleKey: visible]
        )
    }

    func hostDidLeaveParent() {
        if !isParkedInPictureInPicture {
            updateImmersiveVisibility(visible: false)
        }
    }

    // MARK: - Engine Setup & Observations

    private func setupEngine() {
        if !hasInstalledLogBridge {
            hasInstalledLogBridge = true
            if EngineLog.handler == nil {
                EngineLog.handler = { line in
                    if line.contains("ERROR:") || line.contains("error") {
                        InAppLogBridge.shared.warn(tag: "Aether/iOS", message: line)
                    } else if line.contains("[FFmpeg]") || line.contains("[AetherEngine]") {
                        InAppLogBridge.shared.info(tag: "Aether/iOS", message: line)
                    }
                }
            }
        }

        do {
            let instance = try AetherEngine()
            // Bare AetherPlayerView (no AVPlayerViewController): let AetherEngine activate
            // AVAudioSession at play() so E-AC-3 Dolby Atmos / Spatial Audio negotiates cleanly.
            instance.nativeAudioSessionActivationEnabled = true
            instance.deactivatesAudioSessionOnStop = true
            instance.videoGravity = .resizeAspect
            self.engine = instance

            if PictureInPictureSession.isSupported {
                let session = PictureInPictureSession(engine: instance)
                session.canStartAutomaticallyFromInline = true
                session.onRestoreUserInterface = { [weak self] completion in
                    guard let self else {
                        completion(false)
                        return
                    }
                    if PlayerPictureInPictureParking.shared.restore(player: self, completion: completion) {
                        return
                    }
                    completion(true)
                }
                self.pipSession = session
                observePictureInPicture(session)
            }

            observeEngine(instance)
            publishSnapshot()
        } catch {
            let message = "Failed to initialize AetherEngine: \(error.localizedDescription)"
            InAppLogBridge.shared.error(tag: "Aether/iOS", message: message)
            lastSnapshot.errorMessage = message
            lastSnapshot.isLoading = false
            lastSnapshot.isOpening = false
            onSnapshotUpdate(lastSnapshot)
        }
    }

    private func observeEngine(_ engine: AetherEngine) {
        cancellables.removeAll()

        engine.$playbackPhase
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.publishSnapshot()
            }
            .store(in: &cancellables)

        engine.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.publishSnapshot()
            }
            .store(in: &cancellables)

        engine.$errorInfo
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.publishSnapshot()
            }
            .store(in: &cancellables)

        engine.$duration
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.publishSnapshot()
            }
            .store(in: &cancellables)

        // Throttle playback clock to ~250 ms for Compose snapshot and Now Playing sync.
        engine.clock.$currentTime
            .throttle(for: .milliseconds(250), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                self?.publishSnapshot()
            }
            .store(in: &cancellables)

        engine.clock.$bufferedPosition
            .throttle(for: .milliseconds(250), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                self?.publishSnapshot()
            }
            .store(in: &cancellables)

        // Drive subtitle cue updates smoothly from sourceTime and subtitleCues.
        engine.clock.$sourceTime
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshSubtitles()
            }
            .store(in: &cancellables)

        engine.$subtitleCues
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshSubtitles()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest4(
            engine.$audioTracks,
            engine.$activeAudioTrackIndex,
            engine.$subtitleTracks,
            engine.$activeSubtitleTrackIndex
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            guard let self else { return }
            self.tracksGeneration &+= 1
            self.publishSnapshot()
        }
        .store(in: &cancellables)

        Publishers.CombineLatest4(
            engine.$sourceVideoWidth,
            engine.$sourceVideoHeight,
            engine.$videoFormat,
            engine.$sourceDVProfile
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            self?.refreshSubtitles()
            self?.publishSnapshot()
        }
        .store(in: &cancellables)

        Publishers.CombineLatest4(
            engine.$sourceVideoCodecName,
            engine.$activeVideoDecoder,
            engine.$activeAudioDecoder,
            engine.$mediaChapters
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            self?.publishSnapshot()
        }
        .store(in: &cancellables)

        engine.$discChapters
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.publishSnapshot()
            }
            .store(in: &cancellables)

        engine.diagnostics.$liveTelemetry
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.publishSnapshot()
            }
            .store(in: &cancellables)

        // Forward live source reset cleanly when playing live streams.
        engine.liveSourceReset
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                guard let self, let engine = self.engine, !self.isDestroyed else { return }
                if !engine.retryLiveSourceRecovery() {
                    self.retryPlayback()
                }
            }
            .store(in: &cancellables)
    }

    private func observePictureInPicture(_ session: PictureInPictureSession) {
        session.events
            .receive(on: RunLoop.main)
            .sink { [weak self] event in
                guard let self else { return }
                switch event {
                case .willStart:
                    SystemUI.shared.setPictureInPicturePlaceholder(self, visible: true)
                    self.publishSnapshot()
                case .didStart:
                    NotificationCenter.default.post(name: playerPictureInPictureDidStartNotification, object: nil)
                    if !self.isEmbeddedPreviewMode {
                        PlayerPictureInPictureParking.shared.park(player: self)
                    }
                    self.publishSnapshot()
                case .willStop:
                    self.publishSnapshot()
                case .didStop:
                    SystemUI.shared.setPictureInPicturePlaceholder(self, visible: false)
                    NotificationCenter.default.post(name: playerPictureInPictureDidStopNotification, object: nil)
                    self.publishSnapshot()
                case .failedToStart(let reason):
                    SystemUI.shared.setPictureInPicturePlaceholder(self, visible: false)
                    InAppLogBridge.shared.warn(tag: "Aether/PiP", message: "PiP failed to start: \(reason)")
                    self.publishSnapshot()
                default:
                    break
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Loading

    func loadFile(
        _ urlString: String,
        audioUrl: String?,
        requestHeaders: [String: String],
        subtitles: [AetherPluginSubtitle],
        lavfOptions: String
    ) {
        guard !isDestroyed, engine != nil else { return }

        currentSourceUrl = urlString
        currentAudioUrl = audioUrl
        currentRequestHeaders = requestHeaders
        currentSubtitles = subtitles
        if !lavfOptions.isEmpty {
            demuxerLavfOptions = lavfOptions
        }

        guard let mediaURL = resolveURL(urlString) else {
            lastSnapshot.errorMessage = "Invalid media URL"
            lastSnapshot.isLoading = false
            lastSnapshot.isOpening = false
            onSnapshotUpdate(lastSnapshot)
            return
        }

        loadTask?.cancel()
        seekTask?.cancel()
        loadGeneration &+= 1
        let generation = loadGeneration

        hasOpenedAnySource = false
        addedExternalTracksByUrl.removeAll()
        externalTrackIds.removeAll()
        subtitleOverlay.clear()
        reportSubtitleTextIfChanged("")

        var options = LoadOptions()
        options.httpHeaders = requestHeaders
        options.preferredAudioLanguages = preferredAudioLanguages.isEmpty ? ["en", "de"] : preferredAudioLanguages
        options.preferredSubtitleLanguages = preferredSubtitleLanguages
        options.autoplay = desiredPlaying
        options.prepareNativeSubtitles = true
        options.preferredDecodePath = preferredDecodePath
        options.audioShaping = currentAudioShaping
        options.externalSubtitles = buildExternalSubtitles(subtitles, fallbackHeaders: requestHeaders)

        if let decryption = parseClearKeyDecryption(from: lavfOptions.isEmpty ? demuxerLavfOptions : lavfOptions) {
            options.decryption = decryption
        }

        let startPosition = pendingSeekSeconds
        pendingSeekSeconds = nil

        lastSnapshot.isLoading = true
        lastSnapshot.isOpening = true
        lastSnapshot.isEnded = false
        lastSnapshot.errorMessage = ""
        onSnapshotUpdate(lastSnapshot)

        InAppLogBridge.shared.info(
            tag: "Aether/iOS",
            message: "Loading URL via AetherEngine (subtitles=\(options.externalSubtitles.count), audioLangs=\(options.preferredAudioLanguages.joined(separator: ",")), startPos=\(startPosition.map { String(format: "%.1fs", $0) } ?? "nil"))"
        )

        loadTask = Task { @MainActor [weak self] in
            guard let self, let engine = self.engine else { return }
            do {
                _ = try await engine.load(
                    url: mediaURL,
                    startPosition: startPosition,
                    options: options
                )
                guard !self.isDestroyed, self.loadGeneration == generation else { return }
                self.hasOpenedAnySource = true

                if self.currentSpeed != 1.0 {
                    engine.setRate(self.currentSpeed)
                }
                if self.isMutedState {
                    engine.volume = 0.0
                } else {
                    engine.volume = min(max(self.savedUnmutedVolume, 0.0), 1.0)
                }

                if !self.desiredPlaying {
                    engine.pause()
                }

                if let queuedSeek = self.pendingSeekSeconds {
                    self.pendingSeekSeconds = nil
                    await engine.seek(to: max(0.0, queuedSeek))
                }

                if let pendingSubUrl = self.pendingExternalSubtitleUrl {
                    self.pendingExternalSubtitleUrl = nil
                    self.addSubtitleUrl(pendingSubUrl)
                }

                self.publishSnapshot()
            } catch is CancellationError {
                // Expected when switching episodes/sources rapidly or tearing down.
            } catch {
                guard !self.isDestroyed, self.loadGeneration == generation else { return }
                let message = engine.errorInfo?.message ?? error.localizedDescription
                InAppLogBridge.shared.error(tag: "Aether/iOS", message: "AetherEngine load failed: \(message)")
                self.lastSnapshot.errorMessage = message
                self.lastSnapshot.isLoading = false
                self.lastSnapshot.isOpening = false
                self.onSnapshotUpdate(self.lastSnapshot)
            }
        }
    }

    private func buildExternalSubtitles(
        _ subtitles: [AetherPluginSubtitle],
        fallbackHeaders: [String: String]
    ) -> [ExternalSubtitleTrack] {
        subtitles.compactMap { sub in
            guard let url = resolveURL(sub.url) else { return nil }
            let lang = sub.language.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedLang = (lang.isEmpty || lang.caseInsensitiveCompare("unknown") == .orderedSame) ? nil : lang
            return ExternalSubtitleTrack(
                url: url,
                name: sub.name,
                language: normalizedLang,
                httpHeaders: sub.headers ?? (fallbackHeaders.isEmpty ? nil : fallbackHeaders)
            )
        }
    }

    // MARK: - Transport Controls

    var isPlayerPlaying: Bool {
        lastSnapshot.isPlaying
    }

    func playPlayback() {
        desiredPlaying = true
        guard !isDestroyed, let engine else { return }
        if engine.state == .ended {
            retryPlayback()
            return
        }
        engine.play()
        publishSnapshot()
    }

    func pausePlayback() {
        desiredPlaying = false
        guard !isDestroyed, let engine else { return }
        engine.pause()
        publishSnapshot()
    }

    func togglePlayPause() {
        guard !isDestroyed, let engine else { return }
        engine.togglePlayPause()
        desiredPlaying = engine.state == .playing
        publishSnapshot()
    }

    func seekToMs(_ positionMs: Int64, exact: Bool = false) {
        let targetSeconds = max(0.0, Double(positionMs) / 1000.0)
        guard !isDestroyed, let engine else { return }
        if !hasOpenedAnySource || engine.state == .idle || engine.state == .loading {
            pendingSeekSeconds = targetSeconds
            return
        }
        seekTask?.cancel()
        seekTask = Task { @MainActor [weak self] in
            guard let self, !self.isDestroyed, let engine = self.engine else { return }
            if exact {
                await engine.seek(to: targetSeconds, exact: true)
            } else {
                await engine.seek(to: targetSeconds)
            }
            self.refreshSubtitles()
            self.publishSnapshot()
        }
    }

    func seekByMs(_ offsetMs: Int64, exact: Bool = false) {
        guard let engine else { return }
        let baseSeconds = pendingSeekSeconds ?? engine.clock.currentTime
        let targetSeconds = max(0.0, baseSeconds + Double(offsetMs) / 1000.0)
        seekToMs(Int64((targetSeconds * 1000.0).rounded()), exact: exact)
    }

    func retryPlayback() {
        guard let url = currentSourceUrl else { return }
        let resumeSec = engine?.clock.currentTime ?? 0
        if resumeSec > 1.0 && (engine?.state != .ended) {
            pendingSeekSeconds = resumeSec
        }
        loadFile(
            url,
            audioUrl: currentAudioUrl,
            requestHeaders: currentRequestHeaders,
            subtitles: currentSubtitles,
            lavfOptions: demuxerLavfOptions
        )
    }

    func setSpeed(_ speed: Float) {
        let clamped = max(0.25, min(3.0, speed))
        currentSpeed = clamped
        engine?.setRate(clamped)
        publishSnapshot()
    }

    func setVolume(_ volume: Float) {
        let clamped = max(0.0, min(1.0, volume))
        savedUnmutedVolume = clamped
        isMutedState = clamped <= 0.001
        engine?.volume = clamped
        publishSnapshot()
    }

    func setMuted(_ muted: Bool) {
        isMutedState = muted
        engine?.volume = muted ? 0.0 : max(0.05, savedUnmutedVolume)
        publishSnapshot()
    }

    // MARK: - System Controls (Now Playing & PiP)

    func requestSystemPlaying(_ playing: Bool) {
        if let handler = systemControlHandler, handler.handleSetPlaying(playing: playing) {
            return
        }
        if playing {
            playPlayback()
        } else {
            pausePlayback()
        }
    }

    func requestSystemSeekTo(_ positionMs: Int64) {
        if let handler = systemControlHandler, handler.handleSeekTo(positionMs: positionMs) {
            return
        }
        seekToMs(positionMs, exact: true)
    }

    func requestSystemSeekBy(_ offsetMs: Int64, exact: Bool) {
        if let handler = systemControlHandler, handler.handleSeekBy(offsetMs: offsetMs) {
            return
        }
        seekByMs(offsetMs, exact: exact)
    }

    func updateNowPlayingMetadata(title: String, subtitle: String?, artworkUrl: String?) {
        nowPlayingController.updateMetadata(title: title, subtitle: subtitle, artworkUrl: artworkUrl)
        syncNowPlaying(force: true)
    }

    func clearNowPlayingInfo() {
        nowPlayingController.clear()
    }

    private func syncNowPlaying(force: Bool = false) {
        guard !isEmbeddedPreviewMode else { return }
        nowPlayingController.syncPlayback(
            positionMs: lastSnapshot.positionMs,
            durationMs: lastSnapshot.durationMs,
            isPlaying: lastSnapshot.isPlaying,
            playbackSpeed: lastSnapshot.playbackSpeed,
            force: force
        )
    }

    // MARK: - Picture in Picture

    func isPictureInPictureSupported() -> Bool {
        PictureInPictureSession.isSupported && pipSession != nil
    }

    func isPictureInPictureActive() -> Bool {
        pipSession?.isActive ?? false
    }

    func startPictureInPicture() {
        pipSession?.start()
    }

    func setParkedInPictureInPicture(_ parked: Bool) {
        isParkedInPictureInPicture = parked
        publishSnapshot()
    }

    func endPictureInPictureSession() {
        pipSession?.stop()
    }

    // MARK: - Video Layout / Resize / Zoom / Output

    func configureVideoOutput(hardwareDecoder: String) {
        let lower = hardwareDecoder.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        preferredDecodePath = (lower == "no" || lower == "sw" || lower == "software") ? .software : .automatic
    }

    func setNightMode(enabled: Bool, filter: String) {
        let shaping: AudioShaping
        if !enabled {
            shaping = AudioShaping()
        } else if filter.contains("makeup=2.0") {
            shaping = AudioShaping(
                compressor: .init(
                    thresholdDB: -24,
                    ratio: 3,
                    makeupGainDB: 6,
                    attackMilliseconds: 5,
                    releaseMilliseconds: 250,
                    kneeDB: 6
                )
            )
        } else if filter.contains("makeup=5.62") {
            shaping = AudioShaping(
                compressor: .init(
                    thresholdDB: -34,
                    ratio: 6,
                    makeupGainDB: 15,
                    attackMilliseconds: 5,
                    releaseMilliseconds: 250,
                    kneeDB: 6
                )
            )
        } else {
            shaping = AudioShaping(compressor: .night)
        }
        currentAudioShaping = shaping
        engine?.setAudioShaping(shaping)
    }

    func setEmbeddedPreviewMode(_ enabled: Bool) {
        isEmbeddedPreviewMode = enabled
        updateImmersiveVisibility(visible: !enabled && viewIfLoaded?.window != nil)
    }

    func setResize(_ mode: Int) {
        currentResizeMode = mode
        switch mode {
        case 1, 2:
            engine?.videoGravity = .resizeAspectFill
        default:
            engine?.videoGravity = .resizeAspect
        }
        refreshSubtitles()
    }

    func setVideoZoom(_ scale: Double) {
        let clamped = CGFloat(max(1.0, min(3.0, scale)))
        guard abs(clamped - currentZoomScale) > 0.001 else { return }
        currentZoomScale = clamped
        playerView.transform = clamped > 1.001
            ? CGAffineTransform(scaleX: clamped, y: clamped)
            : .identity
    }

    func syncVideoSurfaceLayout(size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        applyVideoContainerLayout()
    }

    private func applyVideoContainerLayout() {
        guard isViewLoaded else { return }
        if currentZoomScale <= 1.001 {
            playerView.frame = view.bounds
        } else {
            playerView.transform = .identity
            playerView.frame = view.bounds
            playerView.transform = CGAffineTransform(scaleX: currentZoomScale, y: currentZoomScale)
        }
        subtitleOverlay.frame = view.bounds
    }

    // MARK: - Tracks & Subtitles

    func applyAudioLanguagePreferences(_ languages: [String]) {
        let cleaned = languages
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        preferredAudioLanguages = cleaned.isEmpty ? ["en", "de"] : cleaned
    }

    func selectAudio(_ trackId: Int) {
        guard let engine else { return }
        engine.selectAudioTrack(index: trackId)
        tracksGeneration &+= 1
        publishSnapshot()
    }

    func selectSubtitle(_ trackId: Int) {
        guard let engine else { return }
        if trackId < 0 {
            engine.clearSubtitle()
            subtitleOverlay.clear()
            reportSubtitleTextIfChanged("")
        } else {
            engine.selectSubtitleTrack(index: trackId)
        }
        tracksGeneration &+= 1
        refreshSubtitles()
        publishSnapshot()
    }

    func addSubtitleUrl(_ urlString: String) {
        guard let engine else { return }
        if !hasOpenedAnySource || engine.state == .idle || engine.state == .loading {
            pendingExternalSubtitleUrl = urlString
            return
        }
        guard let url = resolveURL(urlString) else { return }

        if let existingId = addedExternalTracksByUrl[urlString] {
            engine.selectSubtitleTrack(index: existingId)
            tracksGeneration &+= 1
            publishSnapshot()
            return
        }

        let title = MPVSubtitleRtlFix.displayName(for: urlString)
        let extTrack = ExternalSubtitleTrack(
            url: url,
            name: title.isEmpty ? nil : title,
            language: nil,
            httpHeaders: currentRequestHeaders.isEmpty ? nil : currentRequestHeaders
        )
        let added = engine.addExternalSubtitleTrack(extTrack)
        addedExternalTracksByUrl[urlString] = added.id
        externalTrackIds.insert(added.id)
        engine.selectSubtitleTrack(index: added.id)
        tracksGeneration &+= 1
        publishSnapshot()

        // Run Hebrew RTL punctuation fix asynchronously for remote SRT/VTT files.
        MPVSubtitleRtlFix.prepare(url: urlString, headers: currentRequestHeaders) { [weak self] localPath, _ in
            guard let localPath else { return }
            DispatchQueue.main.async {
                self?.replaceExternalSubtitle(urlString, path: localPath)
            }
        }
    }

    func replaceExternalSubtitle(_ replacedUrl: String, path: String) {
        guard let engine, !isDestroyed else { return }
        let fileURL = URL(fileURLWithPath: path)
        var preservedName: String? = MPVSubtitleRtlFix.displayName(for: replacedUrl)
        var preservedLang: String? = nil

        if let oldId = addedExternalTracksByUrl[replacedUrl] {
            if let existing = engine.subtitleTracks.first(where: { $0.id == oldId }) {
                preservedName = existing.name
                preservedLang = existing.language
            }
            engine.removeExternalSubtitleTrack(id: oldId)
            externalTrackIds.remove(oldId)
            addedExternalTracksByUrl.removeValue(forKey: replacedUrl)
        }

        let replacement = ExternalSubtitleTrack(
            url: fileURL,
            name: preservedName,
            language: preservedLang
        )
        let added = engine.addExternalSubtitleTrack(replacement)
        addedExternalTracksByUrl[replacedUrl] = added.id
        externalTrackIds.insert(added.id)
        engine.selectSubtitleTrack(index: added.id)
        tracksGeneration &+= 1
        publishSnapshot()
    }

    func removeExternalSubtitles() {
        guard let engine else { return }
        pendingExternalSubtitleUrl = nil
        for id in externalTrackIds {
            engine.removeExternalSubtitleTrack(id: id)
        }
        externalTrackIds.removeAll()
        addedExternalTracksByUrl.removeAll()
        engine.clearSubtitle()
        subtitleOverlay.clear()
        reportSubtitleTextIfChanged("")
        tracksGeneration &+= 1
        publishSnapshot()
    }

    func removeExternalSubtitlesAndSelect(_ trackId: Int) {
        removeExternalSubtitles()
        if trackId >= 0 {
            selectSubtitle(trackId)
        }
    }

    func setSubtitleDelayMs(_ delayMs: Int) {
        let seconds = Double(delayMs) / 1000.0
        subtitleDelaySeconds = seconds
        engine?.maximumSubtitleOffsetSeconds = max(15.0, abs(seconds) + 5.0)
        refreshSubtitles()
        publishSnapshot()
    }

    func applySubtitleStyle(
        textColor: String,
        backgroundColor: String,
        outlineColor: String,
        outlineSize: Float,
        bold: Bool,
        fontSize: Float,
        subPos: Int,
        stripSdh: Bool,
        styledOverlay: Bool
    ) {
        let style = AetherSubtitleStyle(
            textColor: AetherSubtitleStyle.parseColor(textColor, fallback: .white),
            backgroundColor: AetherSubtitleStyle.parseColor(backgroundColor, fallback: .clear),
            outlineColor: AetherSubtitleStyle.parseColor(outlineColor, fallback: .black),
            outlineSize: CGFloat(max(0, outlineSize)),
            bold: bold,
            fontSize: CGFloat(max(18, fontSize)),
            subPos: subPos,
            stripSdh: stripSdh,
            styledOverlay: styledOverlay
        )
        currentSubtitleStyle = style
        subtitleOverlay.applyStyle(style)
        refreshSubtitles()
        publishSnapshot()
    }

    private func refreshSubtitles() {
        guard let engine else { return }
        let videoSize = CGSize(
            width: CGFloat(max(0, engine.sourceVideoWidth)),
            height: CGFloat(max(0, engine.sourceVideoHeight))
        )
        let activeText = subtitleOverlay.update(
            cues: engine.subtitleCues,
            currentTime: engine.clock.sourceTime,
            delaySeconds: subtitleDelaySeconds,
            videoSize: videoSize,
            videoGravity: engine.videoGravity
        )
        reportSubtitleTextIfChanged(currentSubtitleStyle.styledOverlay ? activeText : "")
    }

    private func reportSubtitleTextIfChanged(_ text: String) {
        guard text != lastReportedSubtitleText else { return }
        lastReportedSubtitleText = text
        subtitleTextHandler?.onTextChanged(text: text)
    }

    // MARK: - Snapshot Publishing

    private func publishSnapshot() {
        guard let engine else { return }

        let phase = engine.playbackPhase
        let isLoading: Bool
        let isPlaying: Bool
        let isEnded: Bool
        switch phase {
        case .loading, .rebuffering, .stalled, .seeking:
            isLoading = true
            isPlaying = false
            isEnded = false
        case .playing:
            isLoading = false
            isPlaying = true
            isEnded = false
        case .paused:
            isLoading = false
            isPlaying = false
            isEnded = false
        case .ended:
            isLoading = false
            isPlaying = false
            isEnded = true
        case .idle:
            isLoading = !hasOpenedAnySource && currentSourceUrl != nil
            isPlaying = false
            isEnded = false
        case .error:
            isLoading = false
            isPlaying = false
            isEnded = false
        }

        let errorText: String
        if case .error(let msg) = engine.state {
            errorText = engine.errorInfo?.message ?? msg
        } else if !lastSnapshot.errorMessage.isEmpty && !hasOpenedAnySource && engine.state == .idle {
            errorText = lastSnapshot.errorMessage
        } else {
            errorText = ""
        }

        let durationMs = engine.duration.isFinite && engine.duration > 0
            ? Int64((engine.duration * 1000.0).rounded())
            : 0
        let positionMs = engine.clock.currentTime.isFinite && engine.clock.currentTime > 0
            ? Int64((engine.clock.currentTime * 1000.0).rounded())
            : 0
        let bufferedMs = engine.clock.bufferedPosition.isFinite && engine.clock.bufferedPosition > 0
            ? Int64((engine.clock.bufferedPosition * 1000.0).rounded())
            : 0

        let speedBytesPerSec: Int64
        if let mbps = engine.liveTelemetry?.networkThroughputMbps, mbps.isFinite, mbps >= 0 {
            speedBytesPerSec = Int64((mbps * 1_000_000.0 / 8.0).rounded())
        } else {
            speedBytesPerSec = -1
        }

        let activeAudioId = engine.activeAudioTrackIndex
        let audioTracks = engine.audioTracks.enumerated().map { idx, track in
            AetherBridgeTrack(
                index: idx,
                id: track.id,
                title: formattedAudioLabel(track),
                lang: track.language ?? "",
                codec: track.codec,
                selected: activeAudioId == track.id,
                isExternal: track.isExternal
            )
        }

        let activeSubId = engine.activeSubtitleTrackIndex
        let subtitleTracks = engine.subtitleTracks.enumerated().map { idx, track in
            AetherBridgeTrack(
                index: idx,
                id: track.id,
                title: track.name,
                lang: track.language ?? "",
                codec: track.codec,
                selected: activeSubId == track.id,
                isExternal: track.isExternal
            )
        }

        let rawChapters = !engine.mediaChapters.isEmpty ? engine.mediaChapters : engine.discChapters
        let chapters = rawChapters.map { chapter in
            AetherBridgeChapter(startSeconds: chapter.startSeconds, title: chapter.name)
        }

        let selectedAudio = engine.audioTracks.first(where: { $0.id == activeAudioId })
        let selectedSub = engine.subtitleTracks.first(where: { $0.id == activeSubId })

        let mediaInfoJson = buildMediaInfoJson(engine: engine, selectedAudio: selectedAudio)
        let properties = buildPropertiesMap(
            engine: engine,
            selectedAudio: selectedAudio,
            selectedSub: selectedSub
        )

        let isOpening = !hasOpenedAnySource && (engine.state == .loading || engine.state == .idle)

        var snap = AetherBridgeStateSnapshot()
        snap.isLoading = isLoading
        snap.isOpening = isOpening
        snap.isPlaying = isPlaying
        snap.isEnded = isEnded
        snap.durationMs = durationMs
        snap.positionMs = positionMs
        snap.bufferedMs = bufferedMs
        snap.playbackSpeed = currentSpeed
        snap.volume = isMutedState ? 0.0 : savedUnmutedVolume
        snap.videoWidth = Int(max(0, engine.sourceVideoWidth))
        snap.videoHeight = Int(max(0, engine.sourceVideoHeight))
        snap.errorMessage = errorText
        snap.mediaInfoJson = mediaInfoJson
        snap.networkSpeedBytesPerSecond = speedBytesPerSec
        snap.tracksGeneration = tracksGeneration
        snap.audioTracks = audioTracks
        snap.subtitleTracks = subtitleTracks
        snap.chapters = chapters
        snap.properties = properties
        snap.keepsPlaybackInBackground = isPictureInPictureActive() || isParkedInPictureInPicture
        snap.isPictureInPictureSupported = isPictureInPictureSupported()

        lastSnapshot = snap
        onSnapshotUpdate(snap)
        syncNowPlaying()
    }

    private func formattedAudioLabel(_ track: TrackInfo) -> String {
        var label = track.name
        if track.isAtmos && !label.localizedCaseInsensitiveContains("atmos") {
            label += " (Dolby Atmos)"
        }
        return label
    }

    private func buildMediaInfoJson(
        engine: AetherEngine,
        selectedAudio: TrackInfo?
    ) -> String {
        let videoCodec = engine.sourceVideoCodecName ?? ""
        let videoDecoder = engine.activeVideoDecoder ?? ""
        let dvProfile = engine.sourceDVProfile.map { "\($0)" } ?? ""
        let streamFmt = engine.sourceVideoStreamFormat
        let codecProfile = streamFmt?.profile ?? ""
        let pixelFormat = streamFmt?.pixelFormat ?? ""
        let primaries = streamFmt?.colorPrimaries ?? ""
        let colorLevels = streamFmt?.range ?? ""

        let hdrFormat: String
        let gamma: String
        switch engine.sourceVideoFormat {
        case .dolbyVision:
            hdrFormat = "dolby_vision"
            gamma = "pq"
        case .hdr10, .hdr10Plus:
            hdrFormat = "hdr"
            gamma = "pq"
        case .hlg:
            hdrFormat = "hlg"
            gamma = "hlg"
        case .sdr:
            hdrFormat = "sdr"
            gamma = "sdr"
        }

        let audioCodec = selectedAudio?.codec ?? ""
        let audioDecoder = engine.activeAudioDecoder ?? ""
        let audioChannels = (selectedAudio?.channels ?? 0) > 0 ? "\(selectedAudio!.channels)" : ""
        let audioSampleRate = (selectedAudio?.sampleRate ?? 0) > 0 ? "\(selectedAudio!.sampleRate)" : ""
        let audioLang = selectedAudio?.language ?? ""
        let videoBitrateKbps = engine.sourceVideoBitrate > 0 ? Int(engine.sourceVideoBitrate / 1000) : 0
        let audioBitrateKbps = (selectedAudio?.bitrate ?? 0) > 0 ? Int(selectedAudio!.bitrate / 1000) : 0

        let payload: [String: Any] = [
            "engine": "aether",
            "filename": currentSourceUrl ?? "",
            "videoCodec": videoCodec,
            "videoDecoder": videoDecoder,
            "dvProfile": dvProfile,
            "codecProfile": codecProfile,
            "hdrFormat": hdrFormat,
            "gamma": gamma,
            "primaries": primaries,
            "colorLevels": colorLevels,
            "pixelFormat": pixelFormat,
            "videoWidth": Int(max(0, engine.sourceVideoWidth)),
            "videoHeight": Int(max(0, engine.sourceVideoHeight)),
            "fps": engine.sourceVideoFrameRate ?? 0.0,
            "hwdecCurrent": engine.videoRoute == .software ? "software" : "videotoolbox",
            "audioCodec": audioCodec,
            "audioDecoder": audioDecoder,
            "audioChannels": audioChannels,
            "audioSampleRate": audioSampleRate,
            "audioLang": audioLang,
            "videoBitrateKbps": videoBitrateKbps,
            "audioBitrateKbps": audioBitrateKbps,
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }

    private func buildPropertiesMap(
        engine: AetherEngine,
        selectedAudio: TrackInfo?,
        selectedSub: TrackInfo?
    ) -> [String: String] {
        var props: [String: String] = [:]
        if let codec = engine.sourceVideoCodecName {
            props["current-tracks/video/codec"] = codec
        }
        if engine.sourceVideoWidth > 0 {
            props["video-params/w"] = "\(engine.sourceVideoWidth)"
        }
        if engine.sourceVideoHeight > 0 {
            props["video-params/h"] = "\(engine.sourceVideoHeight)"
        }
        if let fps = engine.sourceVideoFrameRate, fps > 0 {
            props["container-fps"] = "\(fps)"
        }
        if engine.sourceVideoBitrate > 0 {
            props["video-bitrate"] = "\(engine.sourceVideoBitrate)"
        }
        if let dv = engine.sourceDVProfile {
            props["current-tracks/video/dolby-vision-profile"] = "\(dv)"
        }
        switch engine.sourceVideoFormat {
        case .dolbyVision, .hdr10, .hdr10Plus:
            props["video-params/gamma"] = "pq"
        case .hlg:
            props["video-params/gamma"] = "hlg"
        case .sdr:
            props["video-params/gamma"] = "sdr"
        }
        if let pixFmt = engine.sourceVideoStreamFormat?.pixelFormat {
            props["video-params/pixelformat"] = pixFmt
        } else if let depth = engine.sourceVideoStreamFormat?.bitDepth {
            props["video-params/pixelformat"] = "p\(depth)"
        }

        if let audio = selectedAudio {
            props["current-tracks/audio/codec"] = audio.codec
            if audio.channels > 0 {
                props["audio-params/channel-count"] = "\(audio.channels)"
            }
            if audio.sampleRate > 0 {
                props["audio-params/samplerate"] = "\(audio.sampleRate)"
            }
            if audio.isAtmos {
                props["current-tracks/audio/codec-profile"] = "Dolby Digital Plus + Dolby Atmos"
            } else if let profile = audio.profile {
                props["current-tracks/audio/codec-profile"] = profile
            }
        }

        props["time-pos"] = "\(engine.clock.currentTime)"
        props["duration"] = "\(engine.duration)"
        props["sid"] = engine.activeSubtitleTrackIndex.map { "\($0)" } ?? "no"
        props["sub-text"] = lastReportedSubtitleText
        props["sub-visibility"] = currentSubtitleStyle.styledOverlay ? "no" : "yes"
        props["sub-outline-size"] = "\(currentSubtitleStyle.outlineSize)"
        if let sub = selectedSub {
            props["current-tracks/sub/codec"] = sub.codec
        }

        return props
    }

    // MARK: - Helpers

    private func resolveURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed)
        }
        if let url = URL(string: trimmed), url.scheme != nil {
            return url
        }
        if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
           let url = URL(string: encoded), url.scheme != nil {
            return url
        }
        return URL(fileURLWithPath: trimmed)
    }

    private func parseClearKeyDecryption(from lavfOptions: String) -> ClearKeyDecryption? {
        guard !lavfOptions.isEmpty else { return nil }
        for part in lavfOptions.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let keyName = pair[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if keyName == "decryption_key" || keyName == "cenc_decryption_key" {
                let hex = pair[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if let keyData = dataFromHex(hex), keyData.count == 16 {
                    return ClearKeyDecryption(defaultKey: keyData)
                }
            }
        }
        return nil
    }

    private func dataFromHex(_ hex: String) -> Data? {
        let cleaned = hex.replacingOccurrences(of: "-", with: "")
        guard cleaned.count % 2 == 0 else { return nil }
        var data = Data(capacity: cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let nextIndex = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<nextIndex], radix: 16) else { return nil }
            data.append(byte)
            index = nextIndex
        }
        return data
    }

    // MARK: - Teardown

    func destroyPlayer() {
        guard !isDestroyed else { return }
        isDestroyed = true
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        seekTask?.cancel()
        seekTask = nil
        cancellables.removeAll()

        pipSession?.stop()
        pipSession = nil
        nowPlayingController.invalidate()
        subtitleOverlay.clear()
        reportSubtitleTextIfChanged("")

        if let engine {
            engine.unbind(view: playerView)
            engine.stop(resetDisplayCriteria: true, finalTeardown: true)
        }
        engine = nil
        updateImmersiveVisibility(visible: false)
    }

    // MARK: - Hardware Keyboard Shortcuts

    private enum KeyboardShortcut: String {
        case togglePlayback = "toggle_playback"
        case seekBackward = "seek_backward"
        case seekForward = "seek_forward"
        case volumeUp = "volume_up"
        case volumeDown = "volume_down"
        case exit

        @MainActor init?(key: UIKey) {
            switch key.charactersIgnoringModifiers {
            case UIKeyCommand.inputEscape: self = .exit
            case UIKeyCommand.inputLeftArrow: self = .seekBackward
            case UIKeyCommand.inputRightArrow: self = .seekForward
            case UIKeyCommand.inputUpArrow: self = .volumeUp
            case UIKeyCommand.inputDownArrow: self = .volumeDown
            case " ": self = .togglePlayback
            default: return nil
            }
        }
    }

    func setKeyboardShortcutsEnabled(_ enabled: Bool) {
        keyboardShortcutsEnabled = enabled
    }

    func setKeyboardShortcutHandler(_ handler: ((String) -> Void)?) {
        keyboardShortcutHandler = handler
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard keyboardShortcutsEnabled, let handler = keyboardShortcutHandler else {
            super.pressesBegan(presses, with: event)
            return
        }

        var unhandled: Set<UIPress> = []
        for press in presses {
            guard let key = press.key, let shortcut = KeyboardShortcut(key: key) else {
                unhandled.insert(press)
                continue
            }
            handler(shortcut.rawValue)
        }

        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }
}

// MARK: - Host (what Compose holds)

@MainActor
final class PlayerHostViewController: UIViewController {
    private var player: AetherPlayerViewController?

    init(player: AetherPlayerViewController) {
        self.player = player
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let player else { return }
        addChild(player)
        player.view.autoresizingMask = []
        player.view.frame = view.bounds
        view.addSubview(player.view)
        player.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let playerView = player?.viewIfLoaded, playerView.superview === view else { return }
        if playerView.frame != view.bounds {
            playerView.frame = view.bounds
        }
    }

    func detachPlayer() {
        guard let player else { return }
        player.willMove(toParent: nil)
        player.view.removeFromSuperview()
        player.removeFromParent()
        self.player = nil
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { player?.hostDidLeaveParent() }
    }

    override var childForStatusBarHidden: UIViewController? { player }
    override var childForStatusBarStyle: UIViewController? { player }
    override var childForHomeIndicatorAutoHidden: UIViewController? { player }
    override var childForScreenEdgesDeferringSystemGestures: UIViewController? { player }
}

// MARK: - Bridge Creator (implements Kotlin protocol)

final class AetherPlayerBridgeCreator: NSObject, NuvioPlayerBridgeCreator {
    func createBridge() -> any NuvioPlayerBridge {
        return AetherPlayerBridgeImpl()
    }

    func closeParkedPictureInPicture() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard PlayerPictureInPictureParking.shared.hasParkedPlayer else { return }
                PlayerPictureInPictureParking.shared.closeParked()
            }
        }
    }
}

// MARK: - Registration (called from Swift app startup)

enum NuvioPlayerRegistration {
    static func register() {
        NuvioPlayerBridgeFactory.shared.registerFactory(creator: AetherPlayerBridgeCreator())
        NuvioSeekPreviewRegistry.shared.registerCreator(creator: FFmpegSeekPreviewGeneratorCreator())
    }
}
