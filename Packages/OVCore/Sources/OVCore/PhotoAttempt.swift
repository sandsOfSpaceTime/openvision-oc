// OpenVision OC - PhotoAttempt.swift
// The order in which the app tries to take one photo (docs/fork/PLAN.md section 8;
// docs/fork/DECISIONS.md 128). Pure: the app carries out the actions with Meta's toolkit, and stops by
// itself when the glasses refuse, because then no other way would work either.

/// One photo: the toolkit's standalone photo first, then a photo from a short video stream, then one of
/// that stream's frames.
public struct PhotoAttempt: Sendable, Equatable {
    /// How the photo was taken.
    public enum Path: String, Sendable, Equatable {
        case standalone
        /// The camera didn't start for the photo until a stream had woken it.
        case standaloneAfterWaking = "standalone after waking the camera"
        case stream
        case liveFrame = "live frame"
    }

    public enum Step: Sendable, Equatable {
        case startingPhoto
        case wakingCamera
        /// The stream that woke the camera has to stop first: both need the camera.
        case stoppingStream
        case takingPhoto
        case stoppingPhoto
        case startingStream
        case takingFromStream
        case done

        /// How long it may take.
        var limit: Duration {
            switch self {
            case .startingPhoto: .seconds(3)
            case .wakingCamera, .startingStream: .seconds(8)
            case .stoppingStream, .stoppingPhoto: .seconds(2)
            // Toolkit 1.1.1 can send a photo over Bluetooth LE, where a big one takes minutes.
            case .takingPhoto: .seconds(15)
            // The toolkit itself gives up after 10 s.
            case .takingFromStream: .seconds(11)
            case .done: .zero
            }
        }
    }

    public enum Event: Sendable, Equatable {
        case photoStarted
        case photoStopped
        /// The standalone photo's data is here.
        case photoArrived
        case photoFailed
        case streamStarted
        case streamStopped
        case streamPhotoArrived
        case streamFailed
        case timeout(Step)
    }

    public enum Action: Sendable, Equatable {
        case startPhoto
        case takePhoto
        case stopPhoto
        case startStream
        case stopStream
        case takeFromStream
        /// Send `timeout` for this step after this long.
        case startTimer(Step, Duration)
        case finish(Path)
        /// The newest frame of the stream, if there is one.
        case useLiveFrame
    }

    public private(set) var step = Step.startingPhoto
    private var isStreaming = false
    private var wasWoken = false

    public init() {}

    public mutating func start() -> [Action] {
        [.startPhoto] + go(to: .startingPhoto)
    }

    public mutating func handle(_ event: Event) -> [Action] {
        if event == .streamStarted { isStreaming = true }
        if event == .streamStopped { isStreaming = false }
        switch (step, event) {
        case (.startingPhoto, .photoStarted):
            return [.takePhoto] + go(to: .takingPhoto)
        case (.startingPhoto, .timeout(.startingPhoto)):
            wasWoken = true
            return [.startStream] + go(to: .wakingCamera)
        case (.wakingCamera, .streamStarted):
            return [.startPhoto]
        case (.wakingCamera, .photoStarted):
            return [.stopStream] + go(to: .stoppingStream)
        case (.stoppingStream, .streamStopped), (.stoppingStream, .timeout(.stoppingStream)):
            return [.takePhoto] + go(to: .takingPhoto)
        case (.takingPhoto, .photoArrived):
            return finish(wasWoken ? .standaloneAfterWaking : .standalone)
        case (.startingPhoto, .photoFailed), (.wakingCamera, .photoFailed), (.stoppingStream, .photoFailed),
             (.takingPhoto, .photoFailed), (.takingPhoto, .timeout(.takingPhoto)),
             (.wakingCamera, .timeout(.wakingCamera)), (.wakingCamera, .streamFailed):
            return [.stopPhoto] + go(to: .stoppingPhoto)
        case (.stoppingPhoto, .photoStopped), (.stoppingPhoto, .timeout(.stoppingPhoto)):
            return isStreaming ? takeFromStream() : [.startStream] + go(to: .startingStream)
        case (.startingStream, .streamStarted):
            return takeFromStream()
        case (.takingFromStream, .streamPhotoArrived):
            return finish(.stream)
        case (.startingStream, .streamFailed), (.startingStream, .timeout(.startingStream)),
             (.takingFromStream, .streamFailed), (.takingFromStream, .timeout(.takingFromStream)):
            step = .done
            return [.useLiveFrame]
        default:
            return []
        }
    }

    private mutating func takeFromStream() -> [Action] {
        [.takeFromStream] + go(to: .takingFromStream)
    }

    private mutating func go(to next: Step) -> [Action] {
        step = next
        return [.startTimer(next, next.limit)]
    }

    private mutating func finish(_ path: Path) -> [Action] {
        step = .done
        return [.finish(path)]
    }
}
