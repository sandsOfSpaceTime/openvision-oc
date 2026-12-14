// OpenVision OC - DeviceKeyStoreTests.swift
// The phone's identity at the gateway (docs/fork/PLAN.md section 6; decision 83): one key for good,
// and a device token that only goes back to the gateway that issued it.

import OVCore
import Security
import XCTest
@testable import OpenVision

final class DeviceKeyStoreTests: XCTestCase {
    private let secrets = SecretStore(service: "test.devicekey.\(UUID().uuidString)")
    private let token = DeviceToken(token: "test-device-token", role: "operator", scopes: ["operator.read"])

    override func tearDown() {
        secrets.deleteAll()
    }

    func testTheKeyIsMadeOnceAndKept() throws {
        let keys = DeviceKeyStore(store: secrets)
        XCTAssertNil(keys.deviceId, "looking doesn't make a key")
        XCTAssertEqual(keys.keyPresence, .notSet)
        let first = try keys.identity().deviceId
        XCTAssertEqual(try keys.identity().deviceId, first)
        XCTAssertEqual(keys.deviceId, first)
        XCTAssertEqual(keys.keyPresence, .set)
        // Another launch.
        XCTAssertEqual(try DeviceKeyStore(store: secrets).identity().deviceId, first)
    }

    func testTheTokenIsOnlyForItsGateway() async throws {
        let keys = DeviceKeyStore(store: secrets)
        let home = try ServeURL("wss://gateway.example")
        let other = try ServeURL("wss://other.example")
        XCTAssertFalse(keys.isPaired(with: home))
        try await keys.tokens(for: home).saveDeviceToken(token)

        XCTAssertTrue(keys.isPaired(with: home))
        XCTAssertFalse(keys.isPaired(with: other))
        XCTAssertTrue(keys.isPaired(withAddress: " wss://GATEWAY.example/ "), "written another way")
        XCTAssertFalse(keys.isPaired(withAddress: "https://gateway.example"))
        let atHome = try await keys.tokens(for: home).loadDeviceToken()
        let elsewhere = try await keys.tokens(for: other).loadDeviceToken()
        XCTAssertEqual(atHome, token)
        XCTAssertNil(elsewhere, "never sent to another host")

        // Another gateway's refusal doesn't delete it.
        try await keys.tokens(for: other).deleteDeviceToken()
        XCTAssertTrue(keys.isPaired(with: home))

        // Another launch reads the same from the Keychain.
        let later = DeviceKeyStore(store: secrets)
        XCTAssertTrue(later.isPaired(with: home))
        XCTAssertFalse(later.isPaired(with: other))
    }

    func testAnotherGatewaysRefusalAfterALaunchKeepsTheToken() async throws {
        let home = try ServeURL("wss://gateway.example")
        let other = try ServeURL("wss://other.example")
        try await DeviceKeyStore(store: secrets).tokens(for: home).saveDeviceToken(token)
        // Nothing read yet in this launch, so the store must look before it deletes.
        let later = DeviceKeyStore(store: secrets)
        try await later.tokens(for: other).deleteDeviceToken()
        XCTAssertTrue(later.isPaired(with: home))
    }

    func testDeletingTheTokenKeepsTheKey() async throws {
        let keys = DeviceKeyStore(store: secrets)
        let gateway = try ServeURL("wss://gateway.example")
        let id = try keys.identity().deviceId
        try await keys.tokens(for: gateway).saveDeviceToken(token)

        try await keys.tokens(for: gateway).deleteDeviceToken()
        XCTAssertFalse(keys.isPaired(with: gateway))
        XCTAssertEqual(keys.tokenPresence, .notSet)
        XCTAssertEqual(keys.deviceId, id, "pairing again keeps the device id")

        try await keys.tokens(for: gateway).saveDeviceToken(token)
        keys.deleteKey()
        XCTAssertEqual(keys.keyPresence, .notSet)
        XCTAssertEqual(keys.tokenPresence, .notSet, "a token is useless without its key")
        XCTAssertNotEqual(try keys.identity().deviceId, id)
    }

    func testALockedKeychainIsNeitherEmptyNorUnpaired() async throws {
        let home = try ServeURL("wss://gateway.example")
        let keys = DeviceKeyStore(store: secrets)
        let id = try keys.identity().deviceId
        try await keys.tokens(for: home).saveDeviceToken(token)

        let locked = DeviceKeyStore(store: SecretStore(service: secrets.service) { errSecInteractionNotAllowed })
        XCTAssertTrue(locked.isPaired(with: home))
        XCTAssertEqual(locked.keyPresence, .unknown)
        XCTAssertThrowsError(try locked.identity(), "no second key") { error in
            XCTAssertEqual(error as? DeviceKeyStoreError, .locked)
        }
        do {
            _ = try await locked.tokens(for: home).loadDeviceToken()
            XCTFail("a token from a locked Keychain")
        } catch {
            XCTAssertEqual(error as? DeviceKeyStoreError, .locked)
        }
        do {
            try await locked.tokens(for: home).saveDeviceToken(token)
            XCTFail("saved to a locked Keychain")
        } catch {
            XCTAssertTrue(locked.lastTokenSaveFailed, "Settings says so")
        }
        XCTAssertEqual(try keys.identity().deviceId, id)
    }

    func testBothItemsAreThisDeviceOnly() async throws {
        let keys = DeviceKeyStore(store: secrets)
        _ = try keys.identity()
        try await keys.tokens(for: try ServeURL("wss://gateway.example")).saveDeviceToken(token)
        let classes = secrets.accessibilityByAccount()
        XCTAssertEqual(classes.count, 2)
        XCTAssertEqual(Set(classes.values), [SecretStore.accessibility])
    }

    func testTheShortIdShowsOnlyItsEnds() {
        let id = "3f9a1c20" + String(repeating: "0", count: 52) + "b7e4"
        XCTAssertEqual(ShortDeviceId.of(id), "3f9a1c20…b7e4")
        XCTAssertEqual(ShortDeviceId.of("short"), "short")
    }
}
