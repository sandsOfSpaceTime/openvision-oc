# Third-party notices

OpenVision OC is a fork of OpenVision. This file lists the notices for code the fork adds,
links or ports. Upstream's own dependencies keep their notices in their packages and under
`Vendor/`.

## OpenVision

<https://github.com/rayl15/OpenVision>, MIT License. The fork keeps upstream's `LICENSE` file
and its copyright line:

> Copyright (c) 2026 OpenVision Contributors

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
commit `847611dc`). Sessions 2.1 and 2.2 port logic from it into `Packages/OVCore`, and each
ported file names its sources in its header:

| `Packages/OVCore` file | Ported from |
| --- | --- |
| `Sources/OVCore/Base64URL.swift`, `DeviceIdentity.swift` | OpenClawKit's `DeviceIdentity.swift` |
| `Sources/OVCore/DeviceAuthPayload.swift` | OpenClawKit's `DeviceAuthPayload.swift`; `packages/gateway-client/src/device-auth.ts` and `connect-auth.ts` |
| `Sources/OVCore/ConnectModels.swift`, `GatewayFrames.swift` | `packages/gateway-protocol/src/schema/frames.ts` |
| `Sources/OVCore/GatewayError.swift` | `packages/gateway-protocol/src/connect-error-details.ts` and `schema/frames.ts` |
| `Sources/OVCore/ChatModels.swift` | `packages/gateway-protocol/src/schema/logs-chat.ts`, `src/gateway/chat-inflight-snapshot.ts`; message text read as OpenClawKit's `GatewayLiveTextProjection.swift` and `packages/gateway-client/src/run-recovery-text.ts` read it |
| `Sources/OVCore/ChatStreamReducer.swift` | OpenClawKit's `GatewayLiveTextProjection.swift`; `packages/gateway-client/src/chat-stream-message.ts` and `chat-stream-projection.ts` |
| `Sources/OVCore/Backoff.swift` | `packages/retry/src/index.ts`; `packages/gateway-client/src/protocol-client.ts` |
| `Sources/OVCore/ConnectFailureAction.swift` | `packages/gateway-client/src/reconnect-policy.ts`; OpenClawKit's `GatewayErrors.swift` |
| `Tests/OVCoreTests/ConnectTests.swift`, the gateway's signature check | `src/gateway/server/ws-connection/handshake-auth-helpers.ts` and `connect-device-proof.ts` |
| `Tests/Vectors/make-vectors.mjs` | `packages/gateway-client/src/device-auth.ts` |
| `Sources/OVCore/GatewayClient.swift`, `GatewayClientTypes.swift` (session 2.2) | `packages/gateway-client/src/protocol-client.ts`, `client.ts`, `timeouts.ts` and `pending-request.ts`; OpenClawKit's `GatewayChannel.swift` |
| `Sources/OVCore/ChatReplyRecovery.swift` (session 2.2) | `packages/gateway-client/src/run-recovery-text.ts` |
| `Sources/OVCore/URLSessionGatewayTransport.swift` (session 2.2) | OpenClawKit's `GatewayWebSocketTransport.swift`: the 16 MiB message limit |
| `Tests/OVCoreTests/ScriptedTransport.swift` (session 2.2) | the waiters of `FakeGatewayWebSocketTask` in OpenClawKit's `Tests/OpenClawKitTests/GatewayNodeSessionTests.swift` |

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
