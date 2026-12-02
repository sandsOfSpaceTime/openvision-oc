// OpenVision OC - BackendVisibility.swift
// Which AI backends and voices the fork's UI offers. With OC_HIDE_BACKENDS (set in project.yml)
// only OpenClaw is shown. The other backends' code stays in the app, so upstream merges stay
// small (docs/fork/PLAN.md section 11).

/// Build-time switches for OpenVision OC.
enum OCBuild {
    /// True when this build hides every backend except OpenClaw.
    #if OC_HIDE_BACKENDS
    static let hidesBackends = true
    #else
    static let hidesBackends = false
    #endif
}

extension AIBackendType {
    /// The backends the UI offers.
    static var visibleCases: [AIBackendType] {
        OCBuild.hidesBackends ? [.openClaw] : allCases
    }
}

extension TTSEngineType {
    /// The speech engines the UI offers. The Grok and OpenAI voices need those hidden backends'
    /// accounts and send every reply to xAI or OpenAI, so they're hidden with them.
    static var visibleCases: [TTSEngineType] {
        OCBuild.hidesBackends ? [.appleSystem, .kokoro] : allCases
    }
}
