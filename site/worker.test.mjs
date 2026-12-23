import assert from "node:assert/strict";
import { test } from "node:test";
import worker, { trusted } from "./worker.js";

const env = { REPOSITORY: "Robotmac01/orrery", REPOSITORY_ID: "1508817339" };
const now = 1_800_000_000;
const good = { iss: "https://token.actions.githubusercontent.com", aud: "orrery-site", exp: now + 300, nbf: now - 5,
  repository: env.REPOSITORY, repository_id: env.REPOSITORY_ID, ref: "refs/heads/main", event_name: "push",
  job_workflow_ref: "Robotmac01/orrery/.github/workflows/site.yml@refs/heads/main" };
const algorithm = { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" };
const make = () => crypto.subtle.generateKey({ ...algorithm, modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]) }, true, ["sign", "verify"]);
const pair = await make(), stranger = await make();
const keys = async () => [{ ...await crypto.subtle.exportKey("jwk", pair.publicKey), kid: "one" }];
const encode = (value) => Buffer.from(typeof value === "string" ? value : JSON.stringify(value)).toString("base64url");
const sign = async (claims, head = { alg: "RS256", kid: "one" }, key = pair.privateKey) => {
  const body = `${encode(head)}.${encode(claims)}`;
  return `${body}.${Buffer.from(await crypto.subtle.sign(algorithm.name, key, Buffer.from(body))).toString("base64url")}`;
};

test("only this project's own workflow on main can publish", async () => {
  assert.equal(await trusted(await sign(good), env, keys, now), true);
  const wrong = { repository: "someone/orrery", repository_id: "1", ref: "refs/heads/other", aud: "else", iss: "https://evil.example",
    exp: now - 1, nbf: now + 600, event_name: "pull_request", job_workflow_ref: "Robotmac01/orrery/.github/workflows/ci.yml@refs/heads/main" };
  for (const [claim, value] of Object.entries(wrong)) {
    assert.equal(await trusted(await sign({ ...good, [claim]: value }), env, keys, now), false, claim);
  }
});

test("forged tokens are refused", async () => {
  assert.equal(await trusted(await sign(good, undefined, stranger.privateKey), env, keys, now), false);
  assert.equal(await trusted(await sign(good, { alg: "none", kid: "one" }), env, keys, now), false);
  assert.equal(await trusted(await sign(good, { alg: "RS256", kid: "two" }), env, keys, now), false);
  const parts = (await sign(good)).split(".");
  parts[1] = encode({ ...good, exp: now + 9e9 });
  assert.equal(await trusted(parts.join("."), env, keys, now), false);
  for (const junk of [undefined, "", "a.b", "a.b.c", "...."]) assert.equal(await trusted(junk, env, keys, now), false);
});

test("the node address cannot send transactions or serve other sites", async () => {
  const ask = (body, headers = {}) => worker.fetch(new Request("https://orrery.example/rpc", { method: "POST", body, headers }), env);
  assert.match((await (await ask('{"id":1,"method":"sendTransaction"}')).json()).error.message, /only reads/);
  assert.equal((await ask("{}", { origin: "https://other.example" })).status, 403);
  assert.equal((await ask("x")).status, 400);
  assert.equal((await ask("x".repeat(100_001))).status, 413);
});

test("one visitor cannot flood the nodes", async () => {
  const busy = { ...env, LIMIT: { limit: async ({ key }) => ({ success: key !== "1.2.3.4" }) } };
  const answer = await worker.fetch(new Request("https://orrery.example/rpc", { method: "POST", headers: { "cf-connecting-ip": "1.2.3.4" }, body: '{"id":7,"method":"getHealth"}' }), busy);
  const { id, error } = await answer.json();
  assert.equal(id, 7);
  assert.match(error.message, /Too many requests/);
});

test("a slow or broken node is passed over quickly", async () => {
  const real = globalThis.fetch, asked = [];
  const good = () => Response.json({ jsonrpc: "2.0", id: 1, result: "good" });
  const ask = async (behave) => {
    asked.length = 0;
    globalThis.fetch = (node) => { asked.push(node); return behave(asked.length); };
    const started = Date.now();
    const answer = await worker.fetch(new Request("https://orrery.example/rpc", { method: "POST", body: '{"id":1,"method":"getHealth"}' }), env);
    return { status: answer.status, ms: Date.now() - started, text: await answer.text() };
  };
  try {
    const slow = await ask((n) => n === 1 ? new Promise(() => {}) : good());
    assert.ok(slow.status === 200 && slow.ms < 2_000, `${slow.ms} ms`);
    const kept = asked[1];
    const next = await ask(good);
    assert.ok(next.ms < 200 && asked.length === 1 && asked[0] === kept, "the good node is asked first next time");
    const broken = await ask((n) => n < 3 ? new Response("no", { status: 500 }) : good());
    assert.ok(broken.status === 200 && broken.ms < 500);
    const busy = await ask((n) => n === 1 ? Response.json({ id: 1, error: { message: "preflight queue full; retry later" } }) : good());
    assert.match(busy.text, /good/);
    assert.equal((await ask(() => Promise.reject(new Error("down")))).status, 502);
  } finally { globalThis.fetch = real; }
});

test("the video can be fetched in pieces", async () => {
  const site = { ...env, SITE: { getWithMetadata: async () => ({ value: new Uint8Array([0, 1, 2, 3, 4, 5, 6, 7, 8, 9]).buffer, metadata: { type: "video/mp4" } }) } };
  const ask = async (range) => {
    const answer = await worker.fetch(new Request("https://orrery.example/a/orrery.abc.mp4", { headers: range ? { range } : {} }), site);
    return [answer.status, answer.headers.get("content-range"), [...new Uint8Array(await answer.arrayBuffer())].join("")];
  };
  assert.deepEqual(await ask(), [200, null, "0123456789"]);
  assert.deepEqual(await ask("bytes=0-1"), [206, "bytes 0-1/10", "01"]);
  assert.deepEqual(await ask("bytes=7-"), [206, "bytes 7-9/10", "789"]);
  assert.deepEqual(await ask("bytes=-2"), [206, "bytes 8-9/10", "89"]);
  assert.deepEqual(await ask("bytes=5-99"), [206, "bytes 5-9/10", "56789"]);
  assert.deepEqual(await ask("bytes=10-"), [416, "bytes */10", ""]);
});

test("publishing without a token is refused", async () => {
  const answer = await worker.fetch(new Request("https://orrery.example/_publish/index.html", { method: "PUT", body: "x" }), env);
  assert.equal(answer.status, 403);
});
