// OpenVision OC - DeviceTokenStore.swift
// Where the gateway client keeps the device token between launches (docs/fork/PLAN.md section 6).
// The app implements it on SecretStore in session 2.3; the probe keeps it in a file. The token
// prints as <redacted> (docs/fork/DECISIONS.md 40).

/// The device token from hello-ok and what it grants.
public struct DeviceToken: Sendable, Equatable {
    public let token: String
    public let role: String
    public let scopes: [String]

    public init(token: String, role: String, scopes: [String]) {
        self.token = token
        self.role = role
        self.scopes = scopes
    }
}

/// Keeps the device token. `GatewayClient` loads it on `start()`, saves it when hello-ok brings a
/// new one, and deletes it when the gateway refuses it.
public protocol DeviceTokenStore: Sendable {
    func loadDeviceToken() async throws -> DeviceToken?
    func saveDeviceToken(_ token: DeviceToken) async throws
    func deleteDeviceToken() async throws
}

extension DeviceToken: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "DeviceToken(token: <redacted>, role: \(role), scopes: \(scopes))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["token": "<redacted>", "role": role, "scopes": scopes], displayStyle: .struct)
    }
}
