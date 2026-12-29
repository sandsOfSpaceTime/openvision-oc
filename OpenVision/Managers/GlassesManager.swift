// OpenVision - GlassesManager.swift
// Singleton manager for Meta Ray-Ban glasses via DAT SDK
// OpenVision OC: toolkit 1.1.1 (docs/fork/PLAN.md section 8). Every toolkit call lives here or in
// OpenVision/OC/Glasses; errors become GlassesProblem messages; logs go through OCLog with ids private.

import Foundation
import SwiftUI
import CoreMedia
import OSLog
import MWDATCore
import MWDATCamera

/// Manages Meta Ray-Ban glasses registration, connection, and camera streaming
@MainActor
final class GlassesManager: ObservableObject {
    // MARK: - Singleton

    static let shared = GlassesManager()

    // MARK: - Published Properties

    /// Whether the app is registered with Meta AI
    @Published var isRegistered: Bool = false

    /// OpenVision OC: the toolkit's registration state, for Diagnostics.
    @Published private(set) var registrationState: RegistrationState = .unavailable

    /// Currently connected device identifier
    @Published var connectedDevice: DeviceIdentifier?

    /// Number of connected devices
    @Published var connectedDeviceCount: Int = 0

    /// Whether camera streaming is active
    @Published var isStreaming: Bool = false

    /// Last captured video frame
    @Published var lastFrame: UIImage?

    /// When `lastFrame` was received. Lets the live loop tell a fresh frame from a stale one when
    /// the Bluetooth stream throttles under head motion (so it doesn't describe an old view).
    private(set) var lastFrameTime: Date = .distantPast

    /// Last captured photo data
    @Published var lastPhotoData: Data?

    /// Error message for UI display
    @Published var errorMessage: String?

    /// OpenVision OC: the device session's state, for Diagnostics. PhotoCapture sets it for its own session.
    @Published var sessionState: DeviceSessionState?

    /// OpenVision OC: a problem no retry can fix (the glasses need a newer toolkit). While set, no
    /// session is started; it clears when the app is relaunched.
    @Published private(set) var blockingProblem: GlassesProblem?

    /// OpenVision OC: a registration request from Meta AI, waiting for the user's answer.
    @Published var registrationPrompt: MetaRegistrationPrompt?

    /// OpenVision OC: the active glasses' battery, worn state, hinges and temperature.
    let stateMonitor = GlassesStateMonitor()

    // MARK: - Private Properties

    // Read each time: in UI tests, MockDeviceKit replaces the shared instance after configure().
    private var wearables: any WearablesInterface { Wearables.shared }
    // 0.9.0 camera lifecycle: DeviceSession owns the device link, Camera owns the camera
    // hardware, camera.stream carries frames. Stopping the camera cascades to the stream.
    private var deviceSession: DeviceSession?
    private var camera: Camera?

    // Listener tokens (retained to keep subscriptions active)
    private var registrationTask: Task<Void, Never>?
    private var devicesTask: Task<Void, Never>?
    private var stateListenerToken: (any AnyListenerToken)?
    private var videoFrameListenerToken: (any AnyListenerToken)?
    private var photoDataListenerToken: (any AnyListenerToken)?
    private var errorListenerToken: (any AnyListenerToken)?
    private var sessionStateToken: (any AnyListenerToken)?
    private var sessionErrorToken: (any AnyListenerToken)?

    // MARK: - Callbacks

    /// Called when a video frame is received
    var onVideoFrame: ((UIImage) -> Void)?

    /// Called with the raw sample buffer for every video frame — used by SessionRecorder to mux
    /// the glasses POV into a movie file without going through UIImage. Independent of `onVideoFrame`.
    var onVideoSampleBuffer: ((CMSampleBuffer) -> Void)?

    /// Called when a photo is captured
    var onPhotoCaptured: ((Data) -> Void)?

    // MARK: - Initialization

    private init() {
        OCLog.info(.glasses, "GlassesManager starting")
        setupRegistrationListener()
        setupDevicesListener()
    }

    // MARK: - Configuration (OpenVision OC)

    /// Configures the toolkit, from the app's init, before anything uses GlassesManager.shared.
    /// Also starts Diagnostics and, in Debug builds launched by the UI tests, the mock glasses.
    static func configure() {
        Diagnostics.start()
        do {
            try Wearables.configure()
            let mode = GlassesProblem.isDeveloperMode() ? "Developer Mode" : "app id"
            OCLog.info(.glasses, "Toolkit configured (\(mode, privacy: .public))")
        } catch {
            OCLog.error(.glasses, "Toolkit configuration failed: \(error: error)")
        }
        #if DEBUG
        MockGlasses.enableIfUITesting()
        #endif
    }

    /// Whether `url` is a toolkit callback from Meta AI. Other links never reach the toolkit.
    nonisolated static func isMetaAICallback(_ url: URL) -> Bool {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.contains { $0.name == "metaWearablesAction" }
    }

    /// Handles a URL the app was opened with: a registration callback, or a registration request
    /// started in Meta AI, which shows MetaRegistrationRequestView.
    func handleURL(_ url: URL) {
        guard Self.isMetaAICallback(url) else {
            OCLog.info(.app, "Opened with a link that isn't from Meta AI: \(url, privacy: .private)")
            return
        }
        OCLog.count(.metaAICallbacks)
        OCLog.info(.glasses, "Meta AI callback: \(url, privacy: .private)")
        Task {
            do {
                let handled = try await wearables.handleUrl(url) { [weak self] request in
                    Task { @MainActor in self?.presentRegistrationRequest(request) }
                }
                OCLog.info(.glasses, "Meta AI callback handled: \(handled)")
            } catch {
                report(GlassesProblem.from(error), while: "handling a Meta AI callback")
            }
        }
    }

    private func presentRegistrationRequest(_ request: RegistrationRequest) {
        OCLog.count(.metaAIRequests)
        OCLog.info(.glasses, "Registration request from Meta AI (flow \(request.flowID, privacy: .private))")
        registrationPrompt = MetaRegistrationPrompt(request: request)
    }

    /// Accepts a request from Meta AI. Returns the problem when it fails; the sheet stays to show it.
    func continueRegistrationRequest(_ prompt: MetaRegistrationPrompt) async -> GlassesProblem? {
        do {
            try await prompt.request.continueRegistration()
            OCLog.info(.glasses, "Registration request from Meta AI accepted")
            if registrationPrompt?.id == prompt.id { registrationPrompt = nil }
            return nil
        } catch {
            let problem = GlassesProblem.from(error)
            report(problem, while: "accepting Meta AI's registration request", show: false)
            return problem
        }
    }

    /// Declines a request from Meta AI and closes the sheet. Existing registration is kept.
    func cancelRegistrationRequest(_ prompt: MetaRegistrationPrompt, returnToMetaAI: Bool) async {
        do {
            try await prompt.request.cancelRegistration(returnToMetaAI: returnToMetaAI)
            OCLog.info(.glasses, "Registration request from Meta AI declined (back to Meta AI: \(returnToMetaAI))")
        } catch {
            report(GlassesProblem.from(error), while: "declining Meta AI's registration request", show: false)
        }
        if registrationPrompt?.id == prompt.id { registrationPrompt = nil }
    }

    // MARK: - Registration

    /// Register app with Meta AI
    func register() async throws {
        OCLog.info(.glasses, "Starting registration")

        // Check if already registered
        if wearables.registrationState == .registered {
            OCLog.info(.glasses, "Already registered")
            isRegistered = true
            return
        }

        // Start registration flow
        OCLog.count(.registrationsStarted)
        do {
            try await wearables.startRegistration()
        } catch {
            let problem = GlassesProblem.from(error)
            if problem == .alreadyRegistered {
                isRegistered = true
                return
            }
            report(problem, while: "starting registration", show: false)
            throw problem
        }
        OCLog.info(.glasses, "Registration initiated, waiting for Meta AI callback")
    }

    /// Unregister app from Meta AI
    func unregister() async {
        OCLog.info(.glasses, "Starting unregistration")

        // Stop streaming first if active
        if isStreaming {
            await stopStreaming()
        }

        do {
            try await wearables.startUnregistration()
            isRegistered = false
            connectedDevice = nil
            connectedDeviceCount = 0
            errorMessage = nil
            OCLog.info(.glasses, "Unregistration successful")
        } catch {
            let problem = GlassesProblem.from(error)
            errorMessage = "Unregister failed: \(problem.message)"
            report(problem, while: "unregistering", show: false)
        }
    }

    /// OpenVision OC: opens Meta AI to install or update the app on the glasses (was in
    /// GlassesSettingsView).
    func openGlassesAppUpdate() async {
        do {
            try await wearables.openDATGlassesAppUpdate()
        } catch {
            let problem = GlassesProblem.from(error)
            errorMessage = "Glasses app update hand-off failed: \(problem.message)"
            report(problem, while: "opening the glasses app update", show: false)
        }
    }

    // MARK: - Streaming

    /// Start camera streaming from glasses
    func startStreaming() async {
        if let blockingProblem {
            errorMessage = blockingProblem.message
            OCLog.info(.glasses, "No session: \(blockingProblem.kind, privacy: .public) until relaunch")
            return
        }

        // Toolkit 1.1 throws notRegistered from createSession: wait for .registered first.
        guard isRegistered else {
            errorMessage = GlassesProblem.notRegistered.message
            OCLog.info(.glasses, "Cannot start streaming - not registered")
            return
        }

        guard !isStreaming else {
            OCLog.info(.glasses, "Already streaming")
            return
        }

        // Check for connected device
        guard let deviceId = connectedDevice else {
            errorMessage = GlassesProblem.notConnected.message
            OCLog.info(.glasses, "Cannot start streaming - no device connected")
            return
        }

        // OpenVision OC: only one device session can exist.
        await PhotoCapture.shared.release()

        OCLog.info(.glasses, "Starting camera stream for device: \(deviceId, privacy: .private)")

        // Diagnostic (issue #55 follow-up): the SDK's own verdict on whether it can drive
        // this hardware — surfaces firmware/SDK mismatches that otherwise fail as an opaque
        // "Device unavailable" at session start.
        if let device = wearables.deviceForIdentifier(deviceId) {
            let compatibility = device.compatibility()
            let name = device.nameOrId(), type = device.deviceType().rawValue, link = device.linkState.logName
            OCLog.info(.glasses, "Device \(name, privacy: .private): type=\(type, privacy: .public) link=\(link, privacy: .public) compatibility=\(compatibility.logName, privacy: .public)")
            if compatibility == .deviceUpdateRequired {
                errorMessage = GlassesProblem.firmwareUpdateRequired.message
            } else if compatibility == .sdkUpdateRequired {
                block(.sdkTooOld)
                return
            }
        } else {
            OCLog.info(.glasses, "deviceForIdentifier returned nil")
        }

        // Request camera permission first (like xmeta does)
        do {
            var status = try await wearables.checkPermissionStatus(.camera)
            OCLog.info(.glasses, "Camera permission status: \(status.logName, privacy: .public)")

            if status != .granted {
                OCLog.info(.glasses, "Requesting camera permission...")
                status = try await wearables.requestPermission(.camera)
                OCLog.info(.glasses, "After request, status: \(status.logName, privacy: .public)")
            }

            guard status == .granted else {
                errorMessage = GlassesProblem.cameraPermissionDenied.message
                OCLog.info(.glasses, "Camera permission not granted")
                return
            }
        } catch {
            let problem = GlassesProblem.from(error)
            errorMessage = "Permission error: \(problem.message)"
            report(problem, while: "checking camera permission", show: false)
            return
        }

        // SpecificDeviceSelector stays the more reliable choice over AutoDeviceSelector
        let specificSelector = SpecificDeviceSelector(device: deviceId)

        let config = StreamConfiguration(
            videoCodec: .raw,
            resolution: .medium,
            frameRate: 30
        )

        do {
            let session = try wearables.createSession(deviceSelector: specificSelector)
            deviceSession = session
            setupSessionListeners(session)

            // Order matters (SDK docs): the session must be STARTED before addCamera —
            // attaching the camera to an idle session returns nil (issue #55, Blayzer test).
            // Subscribe to state before start() so the .started transition can't be missed.
            // The session can abort during startup (starting -> stopping -> stopped) with the
            // reason only on its error publisher, which setupSessionListeners reports.
            let stateStream = session.stateStream()
            OCLog.info(.glasses, "Starting device session...")
            try session.start()

            let started = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await state in stateStream {
                        if state == .started { return true }
                        if state == .stopped { return false }
                    }
                    return false
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    return false
                }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
            guard started else {
                if errorMessage == nil { errorMessage = GlassesProblem.sessionTimedOut.message }
                OCLog.count(.sessionsFailed)
                OCLog.error(.glasses, "Device session failed to reach .started")
                dumpSDKLogs(since: 30)
                session.stop()
                cleanupSessionListeners()
                deviceSession = nil
                return
            }

            guard let cam = try session.addCamera(config: config) else {
                errorMessage = "Failed to attach camera to device session"
                OCLog.count(.sessionsFailed)
                OCLog.error(.glasses, "addCamera returned nil")
                session.stop()
                cleanupSessionListeners()
                deviceSession = nil
                return
            }
            camera = cam

            setupStreamListeners(stream: cam.stream)
            cam.stream.start()
            isStreaming = true
            OCLog.count(.sessionsStarted)
            OCLog.info(.glasses, "Streaming started successfully")
        } catch {
            let problem = GlassesProblem.from(error)
            OCLog.count(.sessionsFailed)
            report(problem, while: "starting the camera stream")
            deviceSession?.stop()
            cleanupStreamListeners()
            cleanupSessionListeners()
            camera = nil
            deviceSession = nil
        }
    }

    /// Stop camera streaming
    func stopStreaming() async {
        guard isStreaming || camera != nil || deviceSession != nil else { return }

        OCLog.info(.glasses, "Stopping camera stream")

        camera?.stop()          // cascades to the stream
        deviceSession?.stop()

        cleanupStreamListeners()
        cleanupSessionListeners()
        camera = nil
        deviceSession = nil
        isStreaming = false
        lastFrame = nil
        lastFrameTime = .distantPast

        OCLog.info(.glasses, "Streaming stopped")
    }

    /// Capture a photo from the glasses camera
    func capturePhoto() async {
        guard isStreaming, let stream = camera?.stream else {
            errorMessage = "Streaming must be active to capture photos"
            return
        }

        OCLog.info(.glasses, "Capturing photo")

        // Non-throwing since 0.9.0; failures surface as StreamError.photoCaptureFailed (after 10 s
        // since 1.1) on the error publisher, which setupStreamListeners routes to errorMessage.
        if !stream.capturePhoto(format: .jpeg) {
            errorMessage = "Failed to start photo capture"
            OCLog.error(.glasses, "capturePhoto returned false")
        }
    }

    // MARK: - Problems (OpenVision OC)

    /// Logs and counts a problem; with `show`, puts its message on screen as errorMessage.
    func report(_ problem: GlassesProblem, while doing: String, show: Bool = true) {
        OCLog.count(problem: problem.kind)
        OCLog.error(.glasses, "Problem while \(doing, privacy: .public): \(problem.kind, privacy: .public)")
        if problem.isTerminal {
            block(problem)
        } else if show {
            errorMessage = problem.message
        }
    }

    /// Stops session attempts until relaunch (toolkit 1.1's insufficientSDKVersion is terminal).
    private func block(_ problem: GlassesProblem) {
        guard blockingProblem == nil else { return }
        blockingProblem = problem
        errorMessage = problem.message
        OCLog.error(.glasses, "Glasses blocked until relaunch: \(problem.kind, privacy: .public)")
    }

    // MARK: - Private Methods

    private func setupRegistrationListener() {
        registrationTask = Task {
            for await state in wearables.registrationStateStream() {
                await MainActor.run {
                    self.registrationState = state
                    if case .registered = state {
                        self.isRegistered = true
                    } else {
                        self.isRegistered = false
                    }
                    OCLog.info(.glasses, "Registration state: \(state.logName, privacy: .public)")
                }
            }
        }
    }

    private func setupDevicesListener() {
        devicesTask = Task {
            for await devices in wearables.devicesStream() {
                await MainActor.run {
                    self.connectedDeviceCount = devices.count
                    self.connectedDevice = devices.first
                    self.stateMonitor.watch(devices.first.flatMap { self.wearables.deviceForIdentifier($0) })
                    OCLog.info(.glasses, "Devices updated: \(devices.count) connected")
                }
            }
        }
    }

    /// OpenVision OC: the session's state and errors for its whole life, not only its start.
    private func setupSessionListeners(_ session: DeviceSession) {
        sessionStateToken = session.statePublisher.listen { [weak self] state in
            Task { @MainActor in
                self?.sessionState = state
                OCLog.info(.glasses, "Device session state: \(state.description, privacy: .public)")
            }
        }
        sessionErrorToken = session.errorPublisher.listen { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                let problem = GlassesProblem(error)
                OCLog.error(.glasses, "Device session error: \(error: error)")
                // Kinds without a message of their own, such as sessionAlreadyStopped after a stop, stay
                // in Diagnostics instead of an alert.
                let active = UIApplication.shared.applicationState == .active
                self.report(problem, while: "running the device session", show: active && !problem.isOther)
            }
        }
    }

    private func cleanupSessionListeners() {
        sessionStateToken = nil
        sessionErrorToken = nil
        sessionState = nil
    }

    private func setupStreamListeners(stream: MWDATCamera.Stream) {
        // State listener
        stateListenerToken = stream.statePublisher.listen { [weak self] state in
            Task { @MainActor in
                switch state {
                case .streaming:
                    self?.isStreaming = true
                case .stopped:
                    self?.isStreaming = false
                default:
                    break
                }
            }
        }

        // Video frame listener
        videoFrameListenerToken = stream.videoFramePublisher.listen { [weak self] frame in
            Task { @MainActor in
                // Hand the raw sample buffer to the recorder (if any). SessionRecorder immediately
                // hops it onto its own writer queue, so this stays cheap even at 30fps.
                self?.onVideoSampleBuffer?(frame.sampleBuffer)
                if let image = frame.makeUIImage() {
                    self?.lastFrame = image
                    self?.lastFrameTime = Date()
                    self?.onVideoFrame?(image)
                }
            }
        }

        // Photo data listener
        photoDataListenerToken = stream.photoDataPublisher.listen { [weak self] photoData in
            Task { @MainActor in
                let data = photoData.data
                self?.lastPhotoData = data
                self?.onPhotoCaptured?(data)
                OCLog.count(.photosCaptured)
                OCLog.info(.glasses, "Photo captured: \(data.count) bytes")
            }
        }

        // Error listener
        errorListenerToken = stream.errorPublisher.listen { [weak self] error in
            Task { @MainActor in
                // The raw video codec pauses by design when the app leaves the foreground
                // (screen lock, app switch) and the SDK reports that as a scary-sounding
                // error ("Critical error, the stream should end" — issue #55). Only alert
                // for errors that happen while the user is actually looking at the app.
                OCLog.count(.streamErrors)
                self?.report(GlassesProblem(error), while: "streaming",
                             show: UIApplication.shared.applicationState == .active)
            }
        }
    }

    /// TEMP DIAGNOSTIC (issue #55 follow-up): the DAT SDK logs its teardown reasons via OSLog,
    /// which `devicectl --console` can't see. The app CAN read its own process's entries, so on
    /// session failure dump every non-Apple subsystem line from the last `seconds`.
    /// OpenVision OC: to os.Logger only, private, as debug lines; not to the exported file.
    private func dumpSDKLogs(since seconds: TimeInterval) {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let position = store.position(date: Date().addingTimeInterval(-seconds))
            let entries = try store.getEntries(at: position)
            var count = 0
            for entry in entries {
                guard let log = entry as? OSLogEntryLog else { continue }
                let sub = log.subsystem
                guard !sub.isEmpty, !sub.hasPrefix("com.apple"), sub != OCLog.subsystem else { continue }
                OCLog.debug(.glasses, "[SDKLOG] \(sub, privacy: .public)/\(log.category, privacy: .public) \(log.composedMessage, privacy: .private)")
                count += 1
            }
            OCLog.info(.glasses, "SDK log dump: \(count) lines from the last \(Int(seconds)) s, in the device log")
        } catch {
            OCLog.error(.glasses, "OSLogStore dump failed: \(error: error)")
        }
    }

    private func cleanupStreamListeners() {
        stateListenerToken = nil
        videoFrameListenerToken = nil
        photoDataListenerToken = nil
        errorListenerToken = nil
    }
}
