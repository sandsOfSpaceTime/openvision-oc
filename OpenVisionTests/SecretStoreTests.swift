// OpenVision OC - SecretStoreTests.swift
// The only Keychain code (docs/fork/PLAN.md sections 10 and 12; decision 82): every item is "after
// first unlock, this device only", including items from earlier builds, and nothing prints a value.

import Security
import XCTest
@testable import OpenVision

final class SecretStoreTests: XCTestCase {
    private let store = SecretStore(service: "test.secrets.\(UUID().uuidString)")
    private let thisDeviceOnly = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

    override func tearDown() {
        store.deleteAll()
    }

    func testWriteReadUpdateDelete() {
        XCTAssertEqual(store.read("a"), .none)
        XCTAssertTrue(store.write(Data("first".utf8), account: "a"))
        XCTAssertEqual(store.read("a"), .value(Data("first".utf8)))
        XCTAssertTrue(store.write(Data("second".utf8), account: "a"))
        XCTAssertEqual(store.read("a"), .value(Data("second".utf8)))
        XCTAssertTrue(store.delete("a"))
        XCTAssertEqual(store.read("a"), .none)
        XCTAssertTrue(store.delete("a"), "deleting nothing is fine")
    }

    func testEveryItemIsThisDeviceOnly() {
        store.write(Data("1".utf8), account: "added")
        store.write(Data("1".utf8), account: "updated")
        store.write(Data("2".utf8), account: "updated")
        XCTAssertEqual(store.accessibilityByAccount(), ["added": thisDeviceOnly, "updated": thisDeviceOnly])
    }

    func testItemsFromEarlierBuildsMoveToThisDeviceOnly() {
        // What upstream's SettingsSecrets wrote: a class that travels in a backup.
        for account in ["kept", "rewritten"] {
            let item: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: store.service,
                kSecAttrAccount as String: account,
                kSecValueData as String: Data("old".utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
            ]
            XCTAssertEqual(SecItemAdd(item as CFDictionary, nil), errSecSuccess)
        }
        store.write(Data("new".utf8), account: "rewritten")
        XCTAssertEqual(store.accessibilityByAccount()["rewritten"], thisDeviceOnly, "an update fixes the class")

        store.tightenAccessibility()
        XCTAssertEqual(store.accessibilityByAccount(), ["kept": thisDeviceOnly, "rewritten": thisDeviceOnly])
        XCTAssertEqual(store.read("kept"), .value(Data("old".utf8)), "the value survives")
        store.tightenAccessibility() // and a second launch changes nothing
        XCTAssertEqual(store.accessibilityByAccount().count, 2)
    }

    func testDeleteAllLeavesOtherServicesAlone() {
        let other = SecretStore(service: store.service + ".other")
        defer { other.deleteAll() }
        store.write(Data("1".utf8), account: "a")
        store.write(Data("2".utf8), account: "b")
        other.write(Data("3".utf8), account: "a")
        XCTAssertTrue(store.deleteAll())
        XCTAssertEqual(store.accessibilityByAccount(), [:])
        XCTAssertEqual(other.read("a"), .value(Data("3".utf8)))
    }

    func testForgetEverythingEmptiesEveryArea() {
        for area in SecretStore.Area.allCases {
            XCTAssertTrue(SecretStore(area).write(Data("x".utf8), account: "test-forget"))
        }
        XCTAssertTrue(SecretStore.forgetEverything())
        for area in SecretStore.Area.allCases {
            XCTAssertEqual(SecretStore(area).accessibilityByAccount(), [:], "\(area)")
        }
    }

    func testTheAreasKeepUpstreamsServiceNames() {
        let bundle = Bundle.main.bundleIdentifier ?? "openvision"
        XCTAssertEqual(SecretStore.Area.settings.service, bundle + ".settings")
        XCTAssertEqual(SecretStore.Area.oauth.service, bundle + ".oauth")
    }

    func testAStoredValueNeverPrints() {
        let stored = SecretStore.Stored.value(Data("hush".utf8))
        var dumped = ""
        dump(stored, to: &dumped)
        for text in ["\(stored)", String(reflecting: stored), dumped] {
            XCTAssertFalse(text.contains("hush"), text)
            XCTAssertFalse(text.contains("bytes"), text)
            XCTAssertTrue(text.contains("<redacted>"), text)
        }
    }
}
