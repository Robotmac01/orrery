// Checks challenges made by Orrery with the official JavaScript SDK, then makes
// good and altered ones for Orrery to judge. See sign_in.rb.
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import * as S from "@stellar/stellar-sdk";
const { WebAuth, Keypair, Operation, TransactionBuilder, Account, Memo } = S;
const NET = S.Networks.PUBLIC, HOME = "example.com", AUTH = "auth.example.com";
const seed = (n) => Keypair.fromRawEd25519Seed(Buffer.alloc(32, n));
const server = seed(1), visitor = seed(2), stranger = seed(3);

const ours = JSON.parse(readFileSync(process.argv[2], "utf8"));
for (const { account, memo, signed } of ours) {
  const read = WebAuth.readChallengeTx(signed, server.publicKey(), NET, HOME, AUTH);
  assert.equal(read.clientAccountID, account);
  assert.equal(read.memo ?? null, memo);
  assert.deepEqual(WebAuth.verifyChallengeTxSigners(signed, server.publicKey(), NET, [visitor.publicKey()], HOME, AUTH), [visitor.publicKey()]);
}

const cases = [];
const good = (name, subject, text) => cases.push({ name, subject, good: true, transaction: sign(text, visitor) });
const sign = (text, ...keys) => { const tx = TransactionBuilder.fromXDR(text, NET); if (keys.length) tx.sign(...keys); return tx.toXDR(); };
const refuses = (text) => assert.throws(() => WebAuth.verifyChallengeTxSigners(text, server.publicKey(), NET, [visitor.publicKey()], HOME, AUTH));
const bad = (name, text) => { refuses(text); cases.push({ name, good: false, transaction: text }); };
const V = visitor.publicKey(), muxed = new S.MuxedAccount(new Account(V, "0"), "77").accountId();
const make = (account = V, { home = HOME, net = NET, auth = AUTH, memo = null, key = server } = {}) => WebAuth.buildChallengeTx(key, account, home, 300, net, auth, memo);

good("plain", V, make());
good("memo", `${V}:123`, make(V, { memo: "123" }));
good("muxed", muxed, make(muxed));
bad("not signed by the visitor", make());
bad("signed by a stranger", sign(make(), stranger));
bad("an extra stranger", sign(make(), visitor, stranger));
bad("another home domain", sign(make(V, { home: "evil.example" }), visitor));
bad("another sign in domain", sign(make(V, { auth: "evil.example" }), visitor));
bad("another server", sign(make(V, { key: stranger }), visitor));
bad("test network", (() => { const tx = TransactionBuilder.fromXDR(make(V, { net: S.Networks.TESTNET }), S.Networks.TESTNET); tx.sign(visitor); return tx.toXDR(); })());

const value = Buffer.alloc(48, 7).toString("base64"), now = Math.floor(Date.now() / 1000);
const custom = (change) => {
  const o = { sequence: "-1", from: now, to: now + 300, ops: [Operation.manageData({ name: `${HOME} auth`, value, source: V })], ...change };
  let b = new TransactionBuilder(new Account(server.publicKey(), o.sequence), { fee: "100", networkPassphrase: NET, timebounds: { minTime: o.from, maxTime: o.to }, memo: o.memo });
  for (const op of o.ops) b = b.addOperation(op);
  const tx = b.build(); tx.sign(server, visitor); return tx.toXDR();
};
const first = Operation.manageData({ name: `${HOME} auth`, value, source: V });
bad("a real sequence number", custom({ sequence: "5" }));
bad("expired", custom({ from: now - 2000, to: now - 1000 }));
bad("no time limit", custom({ from: 0, to: 0 }));
bad("a payment hidden inside", custom({ ops: [first, Operation.payment({ destination: stranger.publicKey(), amount: "1", asset: S.Asset.native(), source: V })] }));
bad("a note that is not from the server", custom({ ops: [first, Operation.manageData({ name: "x", value: "y", source: V })] }));
bad("a short random value", custom({ ops: [Operation.manageData({ name: `${HOME} auth`, value: "abc", source: V })] }));
bad("a text memo", custom({ memo: Memo.text("hello") }));

writeFileSync(process.argv[3], JSON.stringify(cases));
console.log(`${ours.length} sign ins made by Orrery accepted by the JavaScript SDK`);
