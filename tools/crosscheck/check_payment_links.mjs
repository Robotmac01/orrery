// Reads Orrery's payment links and scans their QR codes, then makes links for
// Orrery to read. See payment_links.rb.
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { Keypair } from "@stellar/stellar-sdk";
const load = createRequire(import.meta.url);
const { parseStellarUri } = load("@stellarguard/stellar-uri");
const scan = load("jsqr"), { PNG } = load("pngjs");

const signedBytes = (text) => Buffer.concat([Buffer.alloc(35), Buffer.from([4]), Buffer.from("stellar.sep.7 - URI Scheme" + text)]);

const ours = JSON.parse(readFileSync(process.argv[2], "utf8"));
for (const item of ours) {
  const link = parseStellarUri(item.text);
  assert.equal(link.destination, item.to);
  assert.equal(link.amount ?? null, item.amount);
  assert.equal(link.msg ?? null, item.message);
  assert.equal(link.assetCode ?? null, item.code);
  assert.equal(link.callback ?? null, item.callback);
  // The signature is checked here directly, over the exact text.
  const [unsigned, signature] = item.text.split("&signature=");
  assert.ok(Keypair.fromPublicKey(item.key).verify(signedBytes(unsigned), Buffer.from(decodeURIComponent(signature), "base64")));
  const image = PNG.sync.read(Buffer.from(item.png, "base64"));
  assert.equal(scan(new Uint8ClampedArray(image.data), image.width, image.height)?.data, item.text);
}

const other = Keypair.fromRawEd25519Seed(Buffer.alloc(32, 2));
const cases = [{ amount: "10.5", memo: "Order & 7", message: "Thanks a lot, café" }, { amount: null, memo: null, message: null }].map((fields) => {
  const names = { destination: other.publicKey(), amount: fields.amount, memo: fields.memo, memo_type: fields.memo && "MEMO_TEXT", msg: fields.message, origin_domain: "example.com" };
  const unsigned = "web+stellar:pay?" + new URLSearchParams(Object.entries(names).filter(([, value]) => value));
  const signature = Buffer.from(other.sign(signedBytes(unsigned))).toString("base64");
  return { text: `${unsigned}&signature=${encodeURIComponent(signature)}`, to: other.publicKey(), ...fields };
});
writeFileSync(process.argv[3], JSON.stringify(cases));
console.log(`${ours.length} payment links made by Orrery read by another library, and their QR codes scanned`);
