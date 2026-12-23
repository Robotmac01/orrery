// Builds the site into site/dist, giving every asset a name made from its contents.
// With --publish it then sends what changed to the live site.
import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { gzipSync } from "node:zlib";
import { fileURLToPath } from "node:url";

process.chdir(fileURLToPath(new URL(".", import.meta.url)));
const read = (path) => readFileSync(path);
const src = (name) => read(`src/${name}`).toString();
const files = new Map();
const asset = (name, type, content) => {
  const dot = name.lastIndexOf(".");
  const hashed = `${name.slice(0, dot)}.${createHash("sha256").update(content).digest("hex").slice(0, 12)}${name.slice(dot)}`;
  files.set(`a/${hashed}`, { type, content: Buffer.from(content) });
  return hashed;
};
const fill = (text, values) => text.replace(/\{\{(\w+)\}\}/g, (_, key) => { if (!(key in values)) throw new Error(`Missing ${key}`); return values[key]; });

const sans = asset("sans.woff2", "font/woff2", read("node_modules/@fontsource-variable/instrument-sans/files/instrument-sans-latin-wght-normal.woff2"));
const mono = asset("mono.woff2", "font/woff2", read("node_modules/@fontsource/jetbrains-mono/files/jetbrains-mono-latin-400-normal.woff2"));
const css = asset("site.css", "text/css; charset=utf-8", fill(src("site.css"), { sans, mono }));
const js = "text/javascript; charset=utf-8";
const names = {
  __RUBY_JS__: asset("ruby.js", js, read("node_modules/@ruby/wasm-wasi/dist/browser.umd.js")),
  __RUBY_WASM__: asset("ruby.wasm", "application/wasm", read("node_modules/@ruby/3.4-wasm-wasi/dist/ruby.wasm")),
  __BUNDLE__: asset("orrery.txt", "text/plain; charset=utf-8", execFileSync("ruby", ["bundle.rb"], { maxBuffer: 1e8 })),
};
names.__RUNNER__ = asset("runner.js", js, src("runner.js").replace(/__\w+__/g, (key) => names[key]));
const app = asset("app.js", js, src("app.js").replace("__RUNNER__", names.__RUNNER__));

const ruby = asset("ruby.svg", "image/svg+xml", src("ruby.svg"));
const film = asset("orrery.mp4", "video/mp4", read("../docs/orrery.mp4"));
const poster = asset("poster.png", "image/png", read("src/poster.png"));
const words = asset("video.vtt", "text/vtt; charset=utf-8", src("video.vtt"));

const page = (file, title, description, here) => files.set(file, { type: "text/html; charset=utf-8", content: Buffer.from(fill(src("layout.html"), {
  title, description, sans, css, ruby, poster, stellar: src("stellar.svg.txt").trim(), body: fill(src(file), { film, poster, words, ruby }),
  home: here === "home" ? ' aria-current="page"' : "", guide: here === "guide" ? ' aria-current="page"' : "",
  script: `<script src="/a/${app}" defer></script>`,
})) });
page("404.html", "Page not found: Orrery", "That page does not exist.");
page("guide.html", "Guide: Orrery, a Ruby toolkit for Stellar", "How to read and call Stellar contracts, send payments and handle errors in Ruby.", "guide");
page("video.html", "Watch Orrery in 75 seconds", "Orrery calling Stellar contracts from Ruby, on live mainnet.");
page("index.html", "Orrery: call Stellar contracts from Ruby", "A Ruby toolkit for the Stellar network, with smart contracts. Run it in your browser on live mainnet.", "home");

rmSync("dist", { recursive: true, force: true });
mkdirSync("dist/a", { recursive: true });
for (const [name, { content }] of files) writeFileSync(`dist/${name}`, content);
writeFileSync("dist/types.json", JSON.stringify(Object.fromEntries([...files].map(([name, { type }]) => [name, type]))));
console.log(`Built ${files.size} files`);

if (process.argv.includes("--publish")) {
  const site = process.env.SITE_URL;
  // GitHub's proof of identity lasts a few minutes, so a new one is asked for each file.
  const token = async () => {
    const answer = await fetch(`${process.env.ACTIONS_ID_TOKEN_REQUEST_URL}&audience=orrery-site`, { headers: { authorization: `Bearer ${process.env.ACTIONS_ID_TOKEN_REQUEST_TOKEN}` } });
    return (await answer.json()).value;
  };
  // Pages go last, so they never point at something that is not there yet.
  for (const [name, { type, content }] of files) {
    if (name.startsWith("a/") && (await fetch(`${site}/${name}`, { method: "HEAD" })).ok) { console.log(`Already there: ${name}`); continue; }
    // A video is sent as it is, so that it can be served in pieces.
    const body = type.startsWith("video/") ? content : gzipSync(content, { level: 9 });
    const answer = await fetch(`${site}/_publish/${name}`, { method: "PUT", body, headers: {
      authorization: `Bearer ${await token()}`, "x-type": type, "x-sha256": createHash("sha256").update(body).digest("hex") } });
    if (!answer.ok) throw new Error(`${name}: ${answer.status} ${await answer.text()}`);
    console.log(`Published ${name}, ${body.length} bytes`);
  }
}
