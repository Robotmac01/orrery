// Runs Ruby in the background so the page never freezes. The SDK is the same code
// as the package. Only its network and JSON layers are swapped for the browser's.
importScripts("/a/__RUBY_JS__");

const send = (type, text) => postMessage({ type, text });
self.orreryWrite = (text) => send("out", String(text));
self.orreryRpc = async (body) => {
  const answer = await fetch("/rpc", { method: "POST", headers: { "content-type": "application/json" }, body });
  if (!answer.ok) throw new Error("could not be reached");
  return answer.text();
};

const ready = (async () => {
  const [ruby, code] = await Promise.all([
    WebAssembly.compileStreaming(fetch("/a/__RUBY_WASM__")),
    fetch("/a/__BUNDLE__").then((answer) => { if (!answer.ok) throw new Error("The SDK did not load"); return answer.text(); }),
  ]);
  const { vm } = await self["ruby-wasm-wasi"].DefaultRubyVM(ruby, { consolePrint: false });
  vm.eval(code);
  return vm;
})();
ready.then(() => send("ready"), (error) => send("broken", error.message));

onmessage = async ({ data }) => {
  try {
    const vm = await ready;
    self.orreryCode = data;
    const started = performance.now();
    const result = await vm.evalAsync("OrreryPage.run(JS.global[:orreryCode].to_s)");
    postMessage({ type: "done", ok: result.toString() === "true", ms: performance.now() - started });
  } catch (error) {
    send("out", String(error.message ?? error));
    postMessage({ type: "done", ok: false });
  }
};
