// Reads every sample with the official JavaScript SDK, writes it again and
// compares the bytes.
import { readFileSync } from "node:fs";
import { xdr } from "@stellar/stellar-sdk";

const samples = JSON.parse(readFileSync(process.argv[2], "utf8"));
// Names are matched exactly first. Some differ only in capitals, and a few that
// look alike are cases of a union rather than the type itself, so those are left out.
const isCase = (type) => Object.getPrototypeOf(type).name.endsWith("Base");
const names = new Map(Object.keys(xdr).filter((name) => xdr[name]?.fromXDR && !isCase(xdr[name])).map((name) => [name.toLowerCase(), name]));
const absent = new Set(), failed = [], seen = new Set();
let same = 0;
for (const [name, text] of samples) {
  const type = xdr[names.has(name.toLowerCase()) && xdr[name] && !isCase(xdr[name]) ? name : names.get(name.toLowerCase())];
  if (!type?.fromXDR) { absent.add(name); continue; }
  try {
    const value = type.fromXDR(text, "base64");
    const back = value.toXDR ? value.toXDR("base64") : Buffer.from(type.toXDR(value)).toString("base64");
    if (back !== text) throw new Error("different bytes");
    same++; seen.add(name);
  } catch (error) { failed.push(`${name}: ${error.message.slice(0, 160)}`); }
}
console.log(`${same} values of ${seen.size} types match the JavaScript SDK`);
if (absent.size) console.log(`Checked only as part of a larger type, because the JavaScript SDK does not expose them: ${[...absent].join(", ")}`);
if (failed.length) { console.log(`${failed.length} FAILED\n${[...new Set(failed)].slice(0, 20).join("\n")}`); process.exit(1); }
