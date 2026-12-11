// OpenVision OC - UpstreamLogShim.swift
// Upstream logs with print and NSLog, and some of those lines echo what the user said, prompts,
// search queries, URLs and ids. These two functions have the standard signatures, so they shadow
// Swift.print and Foundation.NSLog for every unqualified call in the app target, upstream merges
// included, without editing upstream files (decision 75). Debug builds print and NSLog as before.
// Release builds send the whole line to os.Logger as private only: NSLog would otherwise write it
// to the device's log in the clear. Not to the on-device file, where it would read only <private>.
// Other modules (the packages, the test bundles) keep Swift.print and Foundation.NSLog. Checked
// with Swift 6.3.3: print(_:to:) still resolves to Swift's, and a @testable client still compiles.

// swiftlint:disable no_print

import Foundation
import os

private let upstreamLogger = Logger(subsystem: OCLog.subsystem, category: OCLog.Category.upstream.rawValue)

func print(_ items: Any..., separator: String = " ", terminator: String = "\n") {
    let line = items.map { String(describing: $0) }.joined(separator: separator)
    #if DEBUG
    Swift.print(line, terminator: terminator)
    #else
    upstreamLogger.info("\(line, privacy: .private)")
    #endif
}

func NSLog(_ format: String, _ args: CVarArg...) {
    #if DEBUG
    withVaList(args) { Foundation.NSLogv(format, $0) }
    #else
    let line = withVaList(args) { NSString(format: format, arguments: $0) as String }
    upstreamLogger.info("\(line, privacy: .private)")
    #endif
}

// swiftlint:enable no_print
