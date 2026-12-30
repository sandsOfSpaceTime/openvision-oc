// OpenVision OC - GlassesProblem.swift
// Every toolkit error the app can meet, as one short message on screen and a kind for Diagnostics
// (docs/fork/PLAN.md section 8, toolkit 1.1). Kinds are case names only: StreamError's
// deviceNotFound and deviceNotConnected carry the device id, which never reaches a kind or a
// message. Pocket mode speaks a photo's whole message (decision 129).

import Foundation
import MWDATCamera
import MWDATCore
import OVCore

enum GlassesProblem: Error, Equatable {
    case alreadyRegistered
    case notRegistered
    /// Meta refused to register the app (RegistrationError.unauthorized).
    case registrationUnauthorized(developerMode: Bool)
    case metaAINotInstalled
    case networkUnavailable
    case configurationInvalid
    case registrationRequestInvalid
    /// Terminal: the glasses need a newer toolkit than this build has. No session is tried again
    /// until the app is relaunched, normally after updating it.
    case sdkTooOld
    case firmwareUpdateRequired
    case glassesAppUpdateRequired
    case tooHot
    case batteryLow
    case peakPower
    case hingesClosed
    case cameraPermissionDenied
    /// It has to be asked for in Meta AI, which opens only with the phone in use.
    case cameraPermissionNeedsPhone
    case photoFailed
    case photoTooBig
    /// Heat, battery or power: a standalone photo doesn't say which, and neither do the glasses' readings.
    case healthCritical
    /// The same error, while the glasses aren't hot and their battery, in percent, isn't low (decision 133).
    case photoRefused(battery: Int)
    case notConnected
    case sessionTimedOut
    case other(kind: String)

    // MARK: - From toolkit errors

    /// Any error from the toolkit, or a GlassesProblem already.
    static func from(_ error: any Error, developerMode: Bool = GlassesProblem.isDeveloperMode()) -> GlassesProblem {
        switch error {
        case let problem as GlassesProblem: return problem
        case let error as RegistrationError: return GlassesProblem(error, developerMode: developerMode)
        case let error as DeviceSessionError: return GlassesProblem(error)
        case let error as StreamError: return GlassesProblem(error)
        case let error as PhotoError: return GlassesProblem(error, thermal: nil, battery: nil)
        case let error as RegistrationRequestError: return GlassesProblem(error)
        case let error as PermissionError: return GlassesProblem(error)
        case let error as NavigationError: return GlassesProblem(error)
        case let error as UnregistrationError: return GlassesProblem(error)
        case let error as WearablesHandleURLError: return GlassesProblem(error)
        default:
            // Domain and code: type(of:) names a bridged error "NSError", and its text may hold a URL.
            let nsError = error as NSError
            return .other(kind: "\(nsError.domain) \(nsError.code)")
        }
    }

    init(_ error: RegistrationError, developerMode: Bool) {
        switch error {
        case .alreadyRegistered: self = .alreadyRegistered
        case .configurationInvalid: self = .configurationInvalid
        case .metaAINotInstalled: self = .metaAINotInstalled
        case .networkUnavailable: self = .networkUnavailable
        case .unauthorized: self = .registrationUnauthorized(developerMode: developerMode)
        case .unknown: self = .other(kind: "registrationUnknown")
        @unknown default: self = .other(kind: "registration\(error.rawValue)")
        }
    }

    init(_ error: DeviceSessionError) {
        switch error {
        case .notRegistered: self = .notRegistered
        case .insufficientSDKVersion: self = .sdkTooOld
        case .datAppOnTheGlassesUpdateRequired, .dwaUnavailable: self = .glassesAppUpdateRequired
        case .thermalCritical, .thermalEmergency: self = .tooHot
        case .batteryCritical: self = .batteryLow
        case .peakPowerShutdown: self = .peakPower
        case .noEligibleDevice: self = .notConnected
        case .sessionAlreadyStopped: self = .other(kind: "sessionAlreadyStopped")
        case .sessionAlreadyExists: self = .other(kind: "sessionAlreadyExists")
        case .sessionIdle: self = .other(kind: "sessionIdle")
        case .capabilityAlreadyActive: self = .other(kind: "capabilityAlreadyActive")
        case .capabilityNotFound: self = .other(kind: "capabilityNotFound")
        case .dwaOutOfStuRange: self = .other(kind: "dwaOutOfStuRange")
        case .unexpectedError: self = .other(kind: "sessionUnexpectedError")
        @unknown default: self = .other(kind: "sessionError")
        }
    }

    init(_ error: StreamError) {
        switch error {
        case .thermalHot: self = .tooHot
        case .batteryLow: self = .batteryLow
        case .peakPowerLimit: self = .peakPower
        case .hingesClosed: self = .hingesClosed
        case .permissionDenied: self = .cameraPermissionDenied
        case .photoCaptureFailed: self = .photoFailed
        case .deviceNotFound, .deviceNotConnected: self = .notConnected
        case .timeout: self = .other(kind: "streamTimeout")
        case .videoStreamingError: self = .other(kind: "videoStreamingError")
        case .audioStreamingError: self = .other(kind: "audioStreamingError")
        case .internalError: self = .other(kind: "streamInternalError")
        @unknown default: self = .other(kind: "streamError")
        }
    }

    /// `thermal` and `battery` are the glasses' readings, which tell why their health is critical.
    init(_ error: PhotoError, thermal: ThermalLevel?, battery: Int?) {
        switch error {
        case .permissionDenied: self = .cameraPermissionDenied
        case .deviceDisconnected: self = .notConnected
        case .deviceHealthCritical:
            switch PhotoRefusal(isHot: thermal?.isHot, battery: battery).reason {
            case .heat: self = .tooHot
            case .battery: self = .batteryLow
            case .neither: self = battery.map { GlassesProblem.photoRefused(battery: $0) } ?? .healthCritical
            case .unknown: self = .healthCritical
            }
        case .captureFailure(let underlying), .sessionSetupFailed(let underlying):
            let cause = underlying.map { GlassesProblem.from($0) }
            self = cause?.refusesPhotos == true ? cause ?? .photoFailed : .photoFailed
        case .notReady: self = .other(kind: "photoNotReady")
        case .busy: self = .other(kind: "photoBusy")
        case .serviceUnavailable: self = .other(kind: "photoServiceUnavailable")
        @unknown default: self = .other(kind: "photoError")
        }
    }

    init(_ error: RegistrationRequestError) {
        switch error {
        case .invalidRequest, .alreadyHandled: self = .registrationRequestInvalid
        case .configurationInvalid: self = .configurationInvalid
        case .networkUnavailable: self = .networkUnavailable
        case .metaAINotInstalled: self = .metaAINotInstalled
        case .registrationFailed: self = .other(kind: "registrationFailed")
        case .cancellationFailed: self = .other(kind: "cancellationFailed")
        }
    }

    init(_ error: PermissionError) {
        switch error {
        case .metaAINotInstalled: self = .metaAINotInstalled
        case .noDevice, .noDeviceWithConnection, .connectionError: self = .notConnected
        case .requestInProgress: self = .other(kind: "permissionRequestInProgress")
        case .requestTimeout: self = .other(kind: "permissionRequestTimeout")
        case .internalError: self = .other(kind: "permissionInternalError")
        @unknown default: self = .other(kind: "permissionError")
        }
    }

    init(_ error: NavigationError) {
        switch error {
        case .metaAINotInstalled: self = .metaAINotInstalled
        case .notRegistered: self = .notRegistered
        @unknown default: self = .other(kind: "navigationError")
        }
    }

    init(_ error: UnregistrationError) {
        switch error {
        case .metaAINotInstalled: self = .metaAINotInstalled
        case .configurationInvalid: self = .configurationInvalid
        case .alreadyUnregistered: self = .other(kind: "alreadyUnregistered")
        case .unknown: self = .other(kind: "unregistrationUnknown")
        @unknown default: self = .other(kind: "unregistrationError")
        }
    }

    init(_ error: WearablesHandleURLError) {
        switch error {
        case .registrationError: self = .other(kind: "callbackRegistrationError")
        case .unregistrationError: self = .other(kind: "callbackUnregistrationError")
        @unknown default: self = .other(kind: "callbackError")
        }
    }

    // MARK: - What to show

    /// Stops session attempts until the app is relaunched.
    var isTerminal: Bool { self == .sdkTooOld }

    /// The glasses won't take a photo in any way, so trying another is no use.
    var refusesPhotos: Bool {
        switch self {
        case .photoFailed, .photoTooBig, .sessionTimedOut, .other: return false
        default: return true
        }
    }

    /// A kind with no message of its own.
    var isOther: Bool {
        if case .other = self { return true }
        return false
    }

    /// A short, public name for Diagnostics and its counters.
    var kind: String {
        switch self {
        case .alreadyRegistered: return "alreadyRegistered"
        case .notRegistered: return "notRegistered"
        case .registrationUnauthorized: return "unauthorized"
        case .metaAINotInstalled: return "metaAINotInstalled"
        case .networkUnavailable: return "networkUnavailable"
        case .configurationInvalid: return "configurationInvalid"
        case .registrationRequestInvalid: return "registrationRequestInvalid"
        case .sdkTooOld: return "insufficientSDKVersion"
        case .firmwareUpdateRequired: return "firmwareUpdateRequired"
        case .glassesAppUpdateRequired: return "glassesAppUpdateRequired"
        case .tooHot: return "tooHot"
        case .batteryLow: return "batteryLow"
        case .peakPower: return "peakPower"
        case .hingesClosed: return "hingesClosed"
        case .cameraPermissionDenied: return "cameraPermissionDenied"
        case .cameraPermissionNeedsPhone: return "cameraPermissionNeedsPhone"
        case .photoFailed: return "photoFailed"
        case .photoTooBig: return "photoTooBig"
        case .healthCritical, .photoRefused: return "healthCritical"
        case .notConnected: return "notConnected"
        case .sessionTimedOut: return "sessionTimedOut"
        case .other(let kind): return kind
        }
    }

    var message: String {
        switch self {
        case .alreadyRegistered:
            return "This app is already registered with Meta AI."
        case .notRegistered:
            return "Register with Meta AI first (Settings → Glasses → Register App)."
        case .registrationUnauthorized(developerMode: true):
            return "Meta didn't let this app register. Turn on Developer Mode in Meta AI (Settings → App Info: "
                + "tap the version 5 times), check the Meta account your glasses use is connected to your "
                + "Wearables Developer Center account, then try again."
        case .registrationUnauthorized(developerMode: false):
            return "Meta didn't let this app register: this build's Meta app id or client token doesn't match "
                + "its Wearables Developer Center project."
        case .metaAINotInstalled:
            return "Install the Meta AI app, sign in, then try again."
        case .networkUnavailable:
            return "No internet connection. Connecting to Meta AI needs one."
        case .configurationInvalid:
            return "This build's Meta settings are invalid (MWDAT in Info.plist)."
        case .registrationRequestInvalid:
            return "That request from Meta AI has expired or was already answered. Start again in Meta AI."
        case .sdkTooOld:
            return "This build is too old for your glasses. Install the newest build from TestFlight."
        case .firmwareUpdateRequired:
            return "Your glasses need a firmware update. Update them in the Meta AI app."
        case .glassesAppUpdateRequired:
            return "The app on your glasses needs an update. Tap Install/Update Glasses App."
        case .tooHot:
            return "Your glasses are too hot. Let them cool down, then try again."
        case .batteryLow:
            return "Your glasses' battery is too low. Charge them, then try again."
        case .peakPower:
            return "Your glasses are at their power limit. Try again in a moment."
        case .hingesClosed:
            return "Your glasses are folded. Unfold them and try again."
        case .cameraPermissionDenied:
            return "Camera access is off. Allow it for OpenVision OC in the Meta AI app."
        case .cameraPermissionNeedsPhone:
            return "The glasses' camera needs your permission. Open OpenVision OC on your phone, then ask again."
        case .photoFailed:
            return "Couldn't take a photo. Try again."
        case .photoTooBig:
            return "The photo is too big to send."
        case .healthCritical:
            return "Your glasses are too hot, low on battery or at their power limit. Give them a rest, then try "
                + "again."
        case .photoRefused(let battery):
            return "The glasses refused the photo, though they aren't hot and their battery is at \(battery) "
                + "percent. Try again in a minute, or turn them off and on."
        case .notConnected:
            return "No glasses connected. Turn them on and check Bluetooth."
        case .sessionTimedOut:
            return "The glasses didn't start a session in time. Try again."
        case .other(let kind):
            return "Glasses error (\(kind)). Diagnostics has the details."
        }
    }

    // MARK: - Developer Mode

    /// Whether this build uses the glasses' Developer Mode: Info.plist's MWDAT MetaAppID is empty, 0
    /// or an unexpanded placeholder, so the toolkit skips attestation (decision 65).
    static func isDeveloperMode(info: [String: Any]? = Bundle.main.infoDictionary) -> Bool {
        let mwdat = info?["MWDAT"] as? [String: Any]
        let appID = (mwdat?["MetaAppID"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        return appID.isEmpty || appID == "0" || appID.hasPrefix("$(")
    }
}

extension GlassesProblem: LocalizedError {
    var errorDescription: String? { message }
}
