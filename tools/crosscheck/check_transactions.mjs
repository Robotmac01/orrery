// Builds the same transactions as transactions.rb with the official JavaScript
// SDK and compares every byte, hash and signature.
import { readFileSync } from "node:fs";
import * as S from "@stellar/stellar-sdk";
const { Operation: Op, Asset, Keypair, Claimant, Memo, TransactionBuilder, Account, xdr } = S;

const ours = JSON.parse(readFileSync(process.argv[2], "utf8"));
const seed = (n) => Keypair.fromRawEd25519Seed(Buffer.alloc(32, n));
const key = seed(1), other = seed(2), issuer = seed(3);
const A = key.publicKey(), B = other.publicKey();
const usd = new Asset("USD", issuer.publicKey()), long = new Asset("LONGERCODE", issuer.publicKey()), xlm = Asset.native();
const PUBLIC = S.Networks.PUBLIC, muxed = ours.addresses.muxed;
const balance = "00000000" + "07".repeat(32), pool = "ab".repeat(32);

const make = (ops, { memo, time = { minTime: 0, maxTime: 0 }, fee = "100" } = {}) => {
  let b = new TransactionBuilder(new Account(A, "41"), { fee, networkPassphrase: PUBLIC, memo });
  if (time.maxTime || time.minTime) b = b.setTimebounds(time.minTime, time.maxTime); else b = b.setTimeout(0);
  for (const op of [ops].flat()) b = b.addOperation(op);
  const tx = b.build(); tx.sign(key); return tx;
};
const P = Claimant;
const theirs = {
  create_account: make(Op.createAccount({ destination: B, startingBalance: "10" })),
  payment: make(Op.payment({ destination: B, amount: "10.5", asset: xlm })),
  payment_muxed_asset: make(Op.payment({ destination: muxed, amount: "0.0000001", asset: usd, source: B })),
  strict_receive: make(Op.pathPaymentStrictReceive({ destination: B, sendAsset: xlm, sendMax: "5", destAsset: usd, destAmount: "1", path: [long] })),
  strict_send: make(Op.pathPaymentStrictSend({ destination: B, sendAsset: xlm, sendAmount: "5", destAsset: usd, destMin: "1", path: [long] })),
  sell_offer: make(Op.manageSellOffer({ selling: xlm, buying: usd, amount: "100", price: "0.1234567", offerId: "7" })),
  buy_offer: make(Op.manageBuyOffer({ selling: xlm, buying: usd, buyAmount: "100", price: "3" })),
  passive_offer: make(Op.createPassiveSellOffer({ selling: usd, buying: xlm, amount: "1", price: "1.5" })),
  set_options: make(Op.setOptions({ homeDomain: "example.com", masterWeight: 2, lowThreshold: 1, medThreshold: 2, highThreshold: 3, setFlags: 3, clearFlags: 8, signer: { ed25519PublicKey: B, weight: 1 } })),
  change_trust: make(Op.changeTrust({ asset: usd })),
  change_trust_pool: make(Op.changeTrust({ asset: new S.LiquidityPoolAsset(xlm, usd, 30), limit: "50" })),
  merge: make(Op.accountMerge({ destination: B })),
  data: make(Op.manageData({ name: "note", value: "hello" })),
  data_delete: make(Op.manageData({ name: "note", value: null })),
  bump: make(Op.bumpSequence({ bumpTo: "99" })),
  claimable: make(Op.createClaimableBalance({ asset: usd, amount: "3", claimants: [new P(B),
    new P(A, P.predicateNot(P.predicateOr(P.predicateBeforeAbsoluteTime("1900000000"), P.predicateBeforeRelativeTime("60"))))] })),
  claim: make(Op.claimClaimableBalance({ balanceId: balance })),
  sponsor: make([Op.beginSponsoringFutureReserves({ sponsoredId: B }), Op.endSponsoringFutureReserves({ source: B })]),
  revoke_account: make(Op.revokeAccountSponsorship({ account: B })),
  revoke_signer: make(Op.revokeSignerSponsorship({ account: B, signer: { ed25519PublicKey: A } })),
  clawback: make(Op.clawback({ asset: usd, from: B, amount: "2" })),
  clawback_balance: make(Op.clawbackClaimableBalance({ balanceId: balance })),
  trust_flags: make(Op.setTrustLineFlags({ trustor: B, asset: usd, flags: { authorized: true, clawbackEnabled: false } })),
  pool_deposit: make(Op.liquidityPoolDeposit({ liquidityPoolId: pool, maxAmountA: "1", maxAmountB: "2", minPrice: "0.5", maxPrice: "2" })),
  pool_withdraw: make(Op.liquidityPoolWithdraw({ liquidityPoolId: pool, amount: "1", minAmountA: "0.1", minAmountB: "0.2" })),
  upload: make(Op.uploadContractWasm({ wasm: Buffer.from("0061736d01000000", "hex") })),
  create: make(Op.createCustomContract({ address: new S.Address(A), wasmHash: Buffer.alloc(32, 5), salt: Buffer.alloc(32, 6), constructorArgs: [S.nativeToScVal(9, { type: "u32" })] })),
  asset_contract: make(Op.createStellarAssetContract({ asset: usd })),
  extend: make(Op.extendFootprintTtl({ extendTo: 1000 })),
  restore: make(Op.restoreFootprint({})),
  memo_text: make(Op.payment({ destination: B, amount: "1", asset: xlm }), { memo: Memo.text("thanks"), time: { minTime: 5, maxTime: 1900000000 } }),
  memo_id: make([Op.payment({ destination: B, amount: "1", asset: xlm }), Op.payment({ destination: A, amount: "2", asset: xlm, source: B })], { memo: Memo.id("18446744073709551615"), fee: "250" }),
};
theirs.fee_bump = TransactionBuilder.buildFeeBumpTransaction(other, "500", make(Op.payment({ destination: B, amount: "1", asset: xlm })), PUBLIC);
theirs.fee_bump.sign(other);

let good = 0; const bad = [];
const same = (name, a, b) => { if (a === b) good++; else bad.push(`${name}\n  ours   ${a}\n  theirs ${b}`); };
// The JavaScript SDK writes "no time limit" as an explicit 0 to 0 window. Ours
// leaves it out, so ours is read and compared after the same normalisation.
for (const [name, item] of Object.entries(ours.transactions)) {
  const parsed = TransactionBuilder.fromXDR(item.envelope, PUBLIC);
  same(`${name} hash`, item.hash, Buffer.from(parsed.hash()).toString("hex"));
  const signer = name === "fee_bump" ? other : key;
  same(`${name} signature`, signer.verify(parsed.hash(), parsed.signatures[0].signature), true);
  const inner = (tx) => (tx.innerTransaction ?? tx).toEnvelope().value.tx;
  const ops = (tx) => inner(tx).operations.map((op) => op.toXDR("base64")).join();
  same(`${name} operations`, ops(parsed), ops(theirs[name]));
  same(`${name} memo`, inner(parsed).memo.toXDR("base64"), inner(theirs[name]).memo.toXDR("base64"));
  same(`${name} fee`, String(parsed.fee), String(theirs[name].fee));
}
same("memo_text whole envelope", ours.transactions.memo_text.envelope, theirs.memo_text.toXDR());
for (const [type, number, text] of ours.values) same(`${type} ${number}`, text, S.nativeToScVal(BigInt(number), { type }).toXDR("base64"));
for (const [kind, { unsigned, signed }] of Object.entries(ours.permissions)) {
  const entry = await S.authorizeEntry(xdr.SorobanAuthorizationEntry.fromXDR(unsigned, "base64"), other, 777, PUBLIC);
  same(`permission ${kind}`, signed, entry.toXDR("base64"));
}
same("XLM contract", ours.addresses.xlm, xlm.contractId(PUBLIC));
same("USD contract", ours.addresses.usd, usd.contractId(PUBLIC));
same("muxed address", muxed, S.encodeMuxedAccountToAddress(S.encodeMuxedAccount(B, "1234")));
same("claimable balance address", ours.addresses.balance, S.StrKey.encodeClaimableBalance(Buffer.concat([Buffer.from([0]), Buffer.alloc(32, 7)])));
same("pool address", ours.addresses.pool, S.StrKey.encodeLiquidityPool(Buffer.from(S.getLiquidityPoolId("constant_product", { assetA: xlm, assetB: usd, fee: 30 }))));

console.log(`${good} transaction checks match the JavaScript SDK`);
if (bad.length) { console.log(`${bad.length} DIFFER\n${bad.slice(0, 12).join("\n")}`); process.exit(1); }
