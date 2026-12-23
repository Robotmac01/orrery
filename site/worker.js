// Serves the Orrery site, passes read only requests to public Stellar nodes, and
// accepts new versions of the site from this project's own GitHub workflow.

const NODES = ["https://mainnet.sorobanrpc.com", "https://rpc.lightsail.network", "https://soroban-rpc.mainnet.stellar.gateway.fm"];
// Everything here only reads. Sending a transaction is deliberately not possible.
const ALLOWED = new Set(["getNetwork", "getHealth", "getVersionInfo", "getFeeStats", "getLatestLedger", "getLedgerEntries",
  "simulateTransaction", "getTransaction", "getTransactions", "getLedgers", "getEvents"]);
// The node that answered last goes first next time.
let first = 0;
const PATIENCE = 1_200;
const ISSUER = "https://token.actions.githubusercontent.com";

const SAFE = {
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
  "strict-transport-security": "max-age=31536000",
  "permissions-policy": "camera=(), microphone=(), geolocation=()",
  "content-security-policy": "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self'; connect-src 'self'; style-src 'self'; font-src 'self'; img-src 'self' data:; media-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
};
const json = (body, status = 200) => Response.json(body, { status, headers: { ...SAFE, "cache-control": "no-store" } });

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/rpc") return rpc(request, env, url);
    if (url.pathname.startsWith("/_publish/")) return publish(request, env, url);
    if (request.method !== "GET" && request.method !== "HEAD") return json({ error: "Not allowed" }, 405);
    return page(request, env, url);
  },
};

async function page(request, env, url) {
  const name = url.pathname === "/" ? "index.html" : ["/guide", "/video"].includes(url.pathname) ? `${url.pathname.slice(1)}.html` : url.pathname.slice(1);
  const asset = name.startsWith("a/");
  if (asset && name.endsWith(".mp4")) return video(request, env, name);
  let found = await env.SITE.getWithMetadata(name, { type: "stream", cacheTtl: asset ? 86400 : 60 });
  let status = 200;
  if (!found.value) {
    if (asset) return json({ error: "Not found" }, 404);
    found = await env.SITE.getWithMetadata("404.html", { type: "stream" });
    status = 404;
    if (!found.value) return json({ error: "Not found" }, 404);
  }
  const headers = new Headers({ ...SAFE, "content-type": found.metadata.type,
    "cache-control": asset ? "public, max-age=31536000, immutable" : "no-cache" });
  if (!asset && status === 200) {
    headers.set("etag", `"${found.metadata.hash}"`);
    if (request.headers.get("if-none-match")?.includes(found.metadata.hash)) return new Response(null, { status: 304, headers });
  }
  // Ruby's browser bridge starts by evaluating a few fixed lines. Only the
  // background runner may do that. It cannot see the page and reaches only this site.
  if (name.startsWith("a/runner.")) headers.set("content-security-policy", "default-src 'none'; script-src 'self' 'unsafe-eval'; connect-src 'self'");
  headers.set("content-encoding", "gzip");
  headers.set("vary", "accept-encoding");
  return new Response(request.method === "HEAD" ? null : found.value, { status, headers, encodeBody: "manual" });
}

// Phones ask for a video in pieces, and refuse to play it when that is ignored.
async function video(request, env, name) {
  const { value, metadata } = await env.SITE.getWithMetadata(name, { type: "arrayBuffer", cacheTtl: 86400 });
  if (!value) return json({ error: "Not found" }, 404);
  const size = value.byteLength;
  const headers = { ...SAFE, "content-type": metadata.type, "accept-ranges": "bytes", "cache-control": "public, max-age=31536000, immutable" };
  const send = (body, status, extra) => new Response(request.method === "HEAD" ? null : body, { status, headers: { ...headers, ...extra } });
  const range = /^bytes=(\d*)-(\d*)$/.exec(request.headers.get("range") ?? "");
  if (!range || range[1] + range[2] === "") return send(value, 200, { "content-length": String(size) });
  const from = range[1] ? Number(range[1]) : Math.max(0, size - Number(range[2]));
  const to = range[1] && range[2] ? Math.min(Number(range[2]), size - 1) : size - 1;
  if (from > to) return send(null, 416, { "content-range": `bytes */${size}` });
  return send(value.slice(from, to + 1), 206, { "content-range": `bytes ${from}-${to}/${size}`, "content-length": String(to - from + 1) });
}

async function rpc(request, env, url) {
  if (request.method !== "POST") return json({ error: "Use POST" }, 405);
  const origin = request.headers.get("origin");
  if (origin && origin !== url.origin) return json({ error: "This address only serves the Orrery site" }, 403);
  const text = await request.text();
  if (text.length > 100_000) return json({ error: "Too large" }, 413);
  let call;
  try { call = JSON.parse(text); } catch { return json({ error: "Not JSON" }, 400); }
  if (!ALLOWED.has(call?.method)) {
    return json({ jsonrpc: "2.0", id: call?.id ?? null, error: { code: -32601, message: "This site only reads. Run Orrery on your own machine to send transactions" } });
  }
  // Public nodes are shared, so one visitor may not use this site to flood them.
  if (env.LIMIT && !(await env.LIMIT.limit({ key: request.headers.get("cf-connecting-ip") ?? "none" })).success) {
    return json({ jsonrpc: "2.0", id: call.id ?? null, error: { code: -32005, message: "Too many requests in one minute. Wait a little, then try again" } });
  }
  const body = JSON.stringify({ jsonrpc: "2.0", id: 1, method: call.method, params: call.params });
  const ask = async (node) => {
    const answer = await fetch(node, { method: "POST", headers: { "content-type": "application/json" }, body, signal: AbortSignal.timeout(20_000) });
    const text = await answer.text();
    // A crowded node says so in an ordinary answer, always a short one.
    const busy = text.length < 2_000 && /"error".*(queue full|retry later|too many requests|rate limit)/is.test(text);
    if (!answer.ok || busy || !answer.headers.get("content-type")?.includes("json")) throw new Error("No use");
    return { node, text };
  };
  // A node that is slow to answer is not waited for. The next one is asked as well, and the first good answer wins.
  const asked = [];
  let best = null;
  for (const node of [...NODES.slice(first), ...NODES.slice(0, first)]) {
    asked.push(ask(node));
    best = await Promise.race([Promise.any(asked).catch(() => null), new Promise((done) => setTimeout(done, PATIENCE, null))]);
    if (best) break;
  }
  best ??= await Promise.any(asked).catch(() => null);
  if (best) {
    first = NODES.indexOf(best.node);
    return new Response(best.text, { headers: { ...SAFE, "content-type": "application/json", "cache-control": "no-store" } });
  }
  return json({ error: "No Stellar node answered" }, 502);
}

// ---------- publishing ----------

// GitHub signs a short lived token that says which repository, branch and workflow
// is running. Checking it means no password or key has to be stored anywhere.
export async function trusted(token, env, keys, now = Date.now() / 1000) {
  const parts = (token ?? "").split(".");
  if (parts.length !== 3) return false;
  const bytes = (text) => Uint8Array.from(atob(text.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
  try {
    const [head, claims] = parts.slice(0, 2).map((part) => JSON.parse(new TextDecoder().decode(bytes(part))));
    if (head.alg !== "RS256") return false;
    const jwk = (await keys()).find((key) => key.kid === head.kid);
    if (!jwk) return false;
    const key = await crypto.subtle.importKey("jwk", { kty: jwk.kty, n: jwk.n, e: jwk.e }, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
    if (!await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, bytes(parts[2]), new TextEncoder().encode(parts.slice(0, 2).join(".")))) return false;
    return claims.iss === ISSUER && claims.aud === "orrery-site" && claims.exp > now && claims.nbf <= now + 30
      && claims.repository === env.REPOSITORY && String(claims.repository_id) === env.REPOSITORY_ID
      && claims.job_workflow_ref === `${env.REPOSITORY}/.github/workflows/site.yml@refs/heads/main`
      && claims.ref === "refs/heads/main" && ["push", "workflow_dispatch"].includes(claims.event_name);
  } catch { return false; }
}

const githubKeys = async () => (await (await fetch(`${ISSUER}/.well-known/jwks`)).json()).keys;

async function publish(request, env, url) {
  if (request.method !== "PUT") return json({ error: "Not allowed" }, 405);
  const token = request.headers.get("authorization")?.replace(/^Bearer /, "");
  if (!await trusted(token, env, githubKeys)) return json({ error: "Not allowed" }, 403);
  const name = url.pathname.slice("/_publish/".length);
  if (!/^(a\/[\w.-]+|(index|guide|video|404)\.html)$/.test(name)) return json({ error: "Bad name" }, 400);
  const body = await request.arrayBuffer();
  const digest = [...new Uint8Array(await crypto.subtle.digest("SHA-256", body))].map((b) => b.toString(16).padStart(2, "0")).join("");
  if (digest !== request.headers.get("x-sha256")) return json({ error: "The file was damaged on the way" }, 400);
  await env.SITE.put(name, body, { metadata: { type: request.headers.get("x-type"), hash: digest.slice(0, 20) } });
  return json({ stored: name, bytes: body.byteLength });
}
