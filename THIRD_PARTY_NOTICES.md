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
(version 5.2.0, its `Crypto` library). Its NOTICE file says:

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

## OpenClawKit

<https://github.com/openclaw/openclaw>, MIT License. Nothing is ported yet. When logic is
ported (session 2.1), its notice goes here and in each ported file's header.
