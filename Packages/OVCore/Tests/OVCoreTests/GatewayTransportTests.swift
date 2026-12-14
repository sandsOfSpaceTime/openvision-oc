// OpenVision OC - GatewayTransportTests.swift
// How the app's transport reports a socket that ended, above all one that never opened because the
// upgrade was refused (docs/fork/DECISIONS.md 49).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OVCore
import Testing

@Suite("Gateway transport: how a socket ended")
struct GatewayTransportTests {
    private func response(_ status: Int) throws -> HTTPURLResponse {
        let url = try #require(URL(string: "https://gateway.example"))
        return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    }

    @Test("A refused upgrade keeps its HTTP status", arguments: [403, 502])
    func refused(status: Int) throws {
        let closed = try URLSessionGatewaySocket.closed(code: 0, reason: nil, response: response(status))
        #expect(closed == .upgradeRefused(status: status))
        #expect(closed.code == 1006)
        #expect(closed.refusedStatus == status)
    }

    @Test("A drop after the upgrade, or without any answer, is a plain 1006")
    func dropped() throws {
        let plain = GatewaySocketClosed(code: 1006, reason: "")
        let afterUpgrade = try URLSessionGatewaySocket.closed(code: 0, reason: nil, response: response(101))
        #expect(afterUpgrade == plain)
        #expect(URLSessionGatewaySocket.closed(code: 0, reason: nil, response: nil) == plain)
        #expect(plain.refusedStatus == nil)
    }

    @Test("A close frame wins, and its reason isn't taken for a status")
    func closeFrame() throws {
        let closed = try URLSessionGatewaySocket.closed(
            code: 1008, reason: Data("HTTP 403".utf8), response: response(101)
        )
        #expect(closed == GatewaySocketClosed(code: 1008, reason: "HTTP 403"))
        #expect(closed.refusedStatus == nil)
    }
}
