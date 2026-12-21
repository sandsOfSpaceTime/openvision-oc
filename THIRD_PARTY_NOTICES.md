# Third-party notices

OpenVision OC is a fork of OpenVision. This file lists the notices for code the fork adds,
links or ports. Upstream's own dependencies keep their notices in their packages and under
`Vendor/`.

## OpenVision

<https://github.com/rayl15/OpenVision>, MIT License. The fork keeps upstream's `LICENSE` file
and its copyright line:

> Copyright (c) 2026 OpenVision Contributors

`Packages/OVCore/Sources/OVCore/SpeechSplitter.swift` (session 3.1) starts from the sentence
boundary rule of upstream's `TextChunking` in `OpenVision/Views/VoiceAgent/VoiceAgentViewModel.swift`.

## swift-crypto

<https://github.com/apple/swift-crypto>, Apache License 2.0. `Packages/OVCore` depends on it
(version 4.5.2, its `Crypto` library). Its NOTICE file says:

> The SwiftCrypto Project
>
> Copyright 2019 The SwiftCrypto Project
>
> The SwiftCrypto Project licenses this file to you under the Apache License, version 2.0 (the
> "License"); you may not use this file except in compliance with the License. You may obtain a
> copy of the License at <https://www.apache.org/licenses/LICENSE-2.0>.
>
> Unless required by applicable law or agreed to in writing, software distributed under the
> License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND,
> either express or implied. See the License for the specific language governing permissions
> and limitations under the License.

On Apple platforms `Crypto` uses Apple's CryptoKit. On Linux, where only the tests run, it builds
BoringSSL, whose licences are listed in swift-crypto's `NOTICE.txt` and `LICENSE.txt`.

## OpenClaw: OpenClawKit and the gateway packages

<https://github.com/openclaw/openclaw>, MIT License, at release 2026.11.3 (tag `v2026.11.3`,
commit `847611dc`). Sessions 2.1, 2.2, 2.4 and 3.1 port logic from it into `Packages/OVCore` and
`Tools/gateway-probe`, and each ported file names its sources in its header:

| `Packages/OVCore` file | Ported from |
| --- | --- |
| `Sources/OVCore/Base64URL.swift`, `DeviceIdentity.swift` | OpenClawKit's `DeviceIdentity.swift` |
| `Sources/OVCore/DeviceAuthPayload.swift` | OpenClawKit's `DeviceAuthPayload.swift`; `packages/gateway-client/src/device-auth.ts` and `connect-auth.ts` |
| `Sources/OVCore/ConnectModels.swift`, `GatewayFrames.swift` | `packages/gateway-protocol/src/schema/frames.ts` |
| `Sources/OVCore/GatewayError.swift` | `packages/gateway-protocol/src/connect-error-details.ts` and `schema/frames.ts` |
| `Sources/OVCore/ChatModels.swift` | `packages/gateway-protocol/src/schema/logs-chat.ts`, `src/gateway/chat-inflight-snapshot.ts`; message text read as OpenClawKit's `GatewayLiveTextProjection.swift` and `packages/gateway-client/src/run-recovery-text.ts` read it; `openclawDisplayContent` first, as `src/shared/assistant-display-content.ts` reads it (session 2.4) |
| `Sources/OVCore/ChatStreamReducer.swift` | OpenClawKit's `GatewayLiveTextProjection.swift`; `packages/gateway-client/src/chat-stream-message.ts` and `chat-stream-projection.ts` |
| `Sources/OVCore/Backoff.swift` | `packages/retry/src/index.ts`; `packages/gateway-client/src/protocol-client.ts` |
| `Sources/OVCore/ConnectFailureAction.swift` | `packages/gateway-client/src/reconnect-policy.ts`; OpenClawKit's `GatewayErrors.swift` |
| `Tests/OVCoreTests/ConnectTests.swift`, the gateway's signature check | `src/gateway/server/ws-connection/handshake-auth-helpers.ts` and `connect-device-proof.ts` |
| `Tests/Vectors/make-vectors.mjs` | `packages/gateway-client/src/device-auth.ts` |
| `Sources/OVCore/GatewayClient.swift`, `GatewayClientTypes.swift` (session 2.2) | `packages/gateway-client/src/protocol-client.ts`, `client.ts`, `timeouts.ts` and `pending-request.ts`; OpenClawKit's `GatewayChannel.swift` |
| `Sources/OVCore/ChatReplyRecovery.swift` (session 2.2) | `packages/gateway-client/src/run-recovery-text.ts` |
| `Sources/OVCore/URLSessionGatewayTransport.swift` (session 2.2) | OpenClawKit's `GatewayWebSocketTransport.swift`: the 16 MiB message limit |
| `Tests/OVCoreTests/ScriptedTransport.swift` (session 2.2) | the waiters of `FakeGatewayWebSocketTask` in OpenClawKit's `Tests/OpenClawKitTests/GatewayNodeSessionTests.swift` |
| `Sources/OVCore/GatewayClientRecovery.swift` (session 2.4) | `packages/gateway-client/src/run-recovery-text.ts`: paging `chat.history` (the fork stops at the run's own turn, decision 97), the session check, fetching cut messages with `chat.message.get`, and the reasons a reply is unavailable |
| `Sources/OVCore/ChatSessionMessages.swift` (session 2.4) | the payloads of `src/gateway/server-session-events.ts` |
| `Sources/OVCore/StopCommand.swift` (session 3.1) | `src/auto-reply/reply/abort-trigger-text.ts`: the stop words, verbatim, and their normalisation; `abort-primitives.ts`; `mentions.ts` (`stripStructuralPrefixes`) and `history.ts`; `abort.ts` (`formatAbortReplyText`): the abort notice |

`Tools/gateway-probe/contract/fake-model.mjs` (sessions 2.2 and 2.4) follows the chat-completion and
tool-call chunks of OpenClaw's `scripts/e2e/mock-openai-server.mjs`. The contract test installs OpenClaw itself from
npm at run time; nothing of it is committed.

OpenClawKit is `apps/shared/OpenClawKit/Sources/OpenClawKit` in that repository. OpenClaw's
`LICENSE` at that tag, the same text as `packages/gateway-client/LICENSE` and
`packages/gateway-protocol/LICENSE`:

```text
MIT License

Copyright (c) 2026 OpenClaw Foundation

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## swift-nio

<https://github.com/apple/swift-nio>, Apache License 2.0. Only `Tools/gateway-probe`, the contract
test's command-line probe, depends on it (version 2.105.3: `NIOCore`, `NIOPosix`, `NIOHTTP1` and
`NIOWebSocket`), with swift-nio's own dependencies swift-atomics 1.3.1, swift-collections 1.7.7
and swift-system 1.9.0, all Apache License 2.0. The app links none of them.
`Tools/gateway-probe/Sources/GatewayProbe/NIOGatewayTransport.swift` is adapted from swift-nio's
`Sources/NIOWebSocketClient/Client.swift` example and keeps its licence header. swift-nio's
`NOTICE.txt` at 2.105.3:

```text
                            The SwiftNIO Project
                            ====================

Please visit the SwiftNIO web site for more information:

  * https://github.com/apple/swift-nio

Copyright 2017, 2018 The SwiftNIO Project

The SwiftNIO Project licenses this file to you under the Apache License,
version 2.0 (the "License"); you may not use this file except in compliance
with the License. You may obtain a copy of the License at:

  https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
License for the specific language governing permissions and limitations
under the License.

Also, please refer to each LICENSE.<component>.txt file, which is located in
the 'license' directory of the distribution file, for the license terms of the
components that this product depends on.

-------------------------------------------------------------------------------

This product is heavily influenced by Netty.

  * LICENSE (Apache License 2.0):
    * https://github.com/netty/netty/blob/4.1/LICENSE.txt
  * HOMEPAGE:
    * https://netty.io

---

This product contains NodeJS's llhttp.

  * LICENSE (MIT):
    * https://github.com/nodejs/llhttp/blob/1e1c5b43326494e97cf8244ff57475eb72a1b62c/LICENSE-MIT
  * HOMEPAGE:
    * https://github.com/nodejs/llhttp

---

This product contains "cpp_magic.h" from Thomas Nixon & Jonathan Heathcote's uSHET

  * LICENSE (MIT):
    * https://github.com/18sg/uSHET/blob/c09e0acafd86720efe42dc15c63e0cc228244c32/lib/cpp_magic.h
  * HOMEPAGE:
    * https://github.com/18sg/uSHET

---

This product contains "sha1.c" and "sha1.h" from FreeBSD (Copyright (C) 1995, 1996, 1997, and 1998 WIDE Project)

  * LICENSE (BSD-3):
    * https://opensource.org/licenses/BSD-3-Clause
  * HOMEPAGE:
    * https://github.com/freebsd/freebsd-src

---

This product contains a derivation of Fabian Fett's 'Base64.swift'.

  * LICENSE (Apache License 2.0):
    * https://github.com/swift-extras/swift-extras-base64/blob/b8af49699d59ad065b801715a5009619100245ca/LICENSE
  * HOMEPAGE:
    * https://github.com/fabianfett/swift-base64-kit

---

This product contains a derivation of "XCTest+AsyncAwait.swift" & "StructuredConcurrencyHelpers" from AsyncHTTPClient.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/swift-server/async-http-client

---

This product contains a derivation of "_TinyArray.swift" from SwiftCertificates.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-certificates

---

This product contains a derivation of the mocking infrastructure from Swift System.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-system

---

This product contains a derivation of "TokenBucket.swift" from Swift Package Manager.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/swiftlang/swift-package-manager
```
