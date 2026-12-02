// OpenVision OC - make-vectors.mjs
// Golden vectors for OVCore's device-auth tests (docs/fork/PLAN.md section 12), made with
// Node's own crypto, an Ed25519 implementation independent of swift-crypto. Run it once with
// Node 20 or later; it writes device-auth-v3.json next to itself, and the tests read that file:
//
//   node Packages/OVCore/Tests/Vectors/make-vectors.mjs
//
// The key is RFC 8032 section 7.1 TEST 1, a published test key that belongs to no device.
// normalizeDeviceMetadataForAuth and buildDeviceAuthPayloadV3 are ported from OpenClaw 2026.11.3,
// packages/gateway-client/src/device-auth.ts (MIT; see THIRD_PARTY_NOTICES.md).

import { createHash, createPrivateKey, createPublicKey, sign, verify } from "node:crypto";
import { writeFileSync } from "node:fs";

const RFC8032_TEST1 = {
  seedHex: "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
  publicHex: "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
  emptyMessageSignatureHex:
    "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
};

// PKCS #8 header for a raw Ed25519 private key (RFC 8410 section 7).
const PKCS8_ED25519_PREFIX = Buffer.from("302e020100300506032b657004220420", "hex");

function normalizeDeviceMetadataForAuth(value) {
  if (typeof value !== "string") {
    return "";
  }
  return value.trim().replace(/[A-Z]/g, (char) => String.fromCharCode(char.charCodeAt(0) + 32));
}

function buildDeviceAuthPayloadV3(params) {
  return [
    "v3",
    params.deviceId,
    params.clientId,
    params.clientMode,
    params.role,
    params.scopes.join(","),
    String(params.signedAtMs),
    params.token ?? "",
    params.nonce,
    normalizeDeviceMetadataForAuth(params.platform),
    normalizeDeviceMetadataForAuth(params.deviceFamily),
  ].join("|");
}

function check(condition, message) {
  if (!condition) {
    throw new Error(`self-check failed: ${message}`);
  }
}

const seed = Buffer.from(RFC8032_TEST1.seedHex, "hex");
const privateKey = createPrivateKey({
  key: Buffer.concat([PKCS8_ED25519_PREFIX, seed]),
  format: "der",
  type: "pkcs8",
});
const publicKey = createPublicKey(privateKey);
const spkiDer = publicKey.export({ format: "der", type: "spki" });
const rawPublic = spkiDer.subarray(spkiDer.length - 32);

check(rawPublic.toString("hex") === RFC8032_TEST1.publicHex, "public key differs from RFC 8032");
check(
  sign(null, Buffer.alloc(0), privateKey).toString("hex") === RFC8032_TEST1.emptyMessageSignatureHex,
  "empty-message signature differs from RFC 8032",
);

const deviceId = createHash("sha256").update(rawPublic).digest("hex");
const base = {
  deviceId,
  clientId: "cli",
  clientMode: "cli",
  role: "operator",
  scopes: ["operator.read", "operator.write"],
  signedAtMs: 1737264000000,
  nonce: "00000000-0000-4000-8000-000000000001",
};
const cases = [
  {
    name: "section-6",
    inputs: { ...base, token: "test-token", platform: "ios", deviceFamily: "iPhone" },
  },
  {
    name: "no-token",
    inputs: { ...base, token: null, platform: "ios", deviceFamily: "iPhone" },
  },
  {
    // Trimmed, and only ASCII A-Z lowercased: the precomposed U+00C4 stays as it is.
    name: "metadata-normalisation",
    inputs: { ...base, token: "test-token", platform: " iOS\t", deviceFamily: "ÄiPhone" },
  },
].map(({ name, inputs }) => {
  const payload = buildDeviceAuthPayloadV3(inputs);
  const signature = sign(null, Buffer.from(payload, "utf8"), privateKey);
  check(verify(null, Buffer.from(payload, "utf8"), publicKey, signature), `${name} does not verify`);
  return { name, inputs, payload, signature: signature.toString("base64url") };
});

const vectors = {
  generatedBy: "Packages/OVCore/Tests/Vectors/make-vectors.mjs",
  node: process.version,
  seedSource: "RFC 8032 section 7.1, TEST 1: a published test key, not a device's",
  seedHex: RFC8032_TEST1.seedHex,
  publicHex: rawPublic.toString("hex"),
  publicSpkiDerHex: spkiDer.toString("hex"),
  publicBase64Url: rawPublic.toString("base64url"),
  deviceId,
  spkiDerSha256: createHash("sha256").update(spkiDer).digest("hex"),
  rfcEmptyMessageSignatureHex: RFC8032_TEST1.emptyMessageSignatureHex,
  cases,
};

writeFileSync(
  new URL("./device-auth-v3.json", import.meta.url),
  `${JSON.stringify(vectors, null, 2)}\n`,
);
