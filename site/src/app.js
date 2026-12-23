const USDC = "USDC:GA5ZSEJYB37JRC5AVCIA5MOP4RHTM335X2KGX3IHOJAPP5RE34K4KZVN";
const EXAMPLES = [
  ["Read a token", "Asks the USDC contract about itself. Its functions come from the contract, so nothing had to be set up first.",
`stellar = Orrery::Client.new
usdc = stellar.asset_contract("${USDC}")

puts "#{usdc.read(:symbol)} has #{usdc.read(:decimals)} decimals"
puts "Contract #{usdc.address}"
puts
puts "You can call:"
puts usdc.functions.first(8)`],
  ["Prove it", "Takes transactions people sent a moment ago, rebuilds each one, and checks its hash and signature.",
`stellar = Orrery::Client.new
recent = stellar.recent(ledgers: 2, limit: 20)

recent.each do |receipt|
  tx = receipt.transaction
  same = tx.id == receipt.id
  signed = tx.signed_by?(tx.payer)
  puts "#{receipt.id[0, 16]}  hash #{same ? "matches" : "DIFFERS"}, " \\
       "#{signed ? "signature valid" : "signed by another key"}"
end`],
  ["Explore contracts", "Finds contracts being used right now and shows what each one can do.",
`stellar = Orrery::Client.new
calls = stellar.recent(ledgers: 2, limit: 20, contract_calls: true)
               .map { |receipt| receipt.transaction.call }

calls.uniq { |call| call[:contract] }.first(3).each do |call|
  contract = stellar.contract(call[:contract])
  puts "#{contract.address}, just used for #{call[:function]}"
  puts contract.functions.first(4).map { |f| "  #{f}" }
  puts
rescue Orrery::Error => e
  puts "  #{e.message}\\n\\n"
end`],
  ["Get a clear error", "Tries to move more money than an account has. This is only checked, never sent.",
`stellar = Orrery::Client.new
sender = stellar.recent(limit: 1).first.transaction.payer
xlm = stellar.asset_contract("XLM")

begin
  xlm.prepare(:transfer,
              { from: sender, to: sender, amount: 10**17 },
              source: sender)
rescue Orrery::ContractError => e
  puts e.name
  puts e.explanation
end`],
  ["Follow payments", "The latest XLM transfers, from payments and contracts alike.",
`stellar = Orrery::Client.new
xlm = stellar.asset_contract("XLM")

xlm.events(topics: [:transfer], ledgers: 5, limit: 12).each do |event|
  amount = event.value.is_a?(Hash) ? event.value[:amount] : event.value
  from, to = event.topics[1, 2].map { |a| "#{a.to_s[0, 6]}...#{a.to_s[-4..]}" }
  puts "#{from} to #{to}  #{Orrery::Amount.format(amount)} XLM"
end`],
  ["Price a call", "Works out what a transfer would cost before anyone signs.",
`stellar = Orrery::Client.new
sender = stellar.recent(limit: 1).first.transaction.payer
puts "Balance: #{stellar.balance(sender)} XLM"

call = stellar.asset_contract("XLM").prepare(
  :transfer,
  { from: sender, to: sender, amount: 1 },
  source: sender
)
puts "Cost: at most #{Orrery::Amount.format(call.transaction.fee)} XLM"
puts "Signatures still needed: #{call.waiting_for.length}"`],
];

const $ = (id) => document.getElementById(id);
const code = $("code"), paint = $("paint"), output = $("output"), run = $("run"), state = $("state"), reset = $("reset");
const drafts = EXAMPLES.map((example) => example[2]);
let current = 0, worker, running = false, printed = "";

const escape = (text) => text.replace(/[&<>]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" })[c]);
const RULES = /(#(?!\{)[^\n]*)|("(?:\\.|[^"\\])*")|(\b(?:def|do|end|if|else|elsif|unless|rescue|begin|puts|require|true|false|nil|each|class|module|return)\b)|((?<![\w:]):\w+|\b\w+:(?!:))|(\b\d[\d_]*\b)/g;
const colour = (text) => {
  let html = "", at = 0;
  for (const found of text.matchAll(RULES)) {
    const kind = "cskyn"[found.slice(1).findIndex((part) => part !== undefined)];
    html += escape(text.slice(at, found.index)) + `<span class="${kind}">${escape(found[0])}</span>`;
    at = found.index + found[0].length;
  }
  return html + escape(text.slice(at)) + "\n";
};
document.querySelectorAll("pre.sample code").forEach((block) => { block.innerHTML = colour(block.textContent).trimEnd(); block.parentElement.tabIndex = 0; });

if (code) {
  const draw = () => {
    paint.innerHTML = colour(code.value);
    drafts[current] = code.value;
    reset.hidden = code.value === EXAMPLES[current][2];
  };
  const pick = (index) => {
    if (running) stop();
    current = index;
    code.value = drafts[index];
    code.scrollTo(0, 0);
    $("about").textContent = EXAMPLES[index][1];
    [...$("tabs").children].forEach((tab, i) => tab.setAttribute("aria-pressed", i === index));
    show("");
    state.textContent = "";
    draw();
  };
  const show = (text, bad = false) => { printed = text; output.textContent = text; output.classList.toggle("bad", bad); };
  const busy = (on) => { running = on; run.textContent = on ? "Stop" : "Run"; run.setAttribute("aria-busy", on); };

  const start = () => {
    worker = new Worker("/a/__RUNNER__");
    worker.onerror = () => fail("Ruby could not start in this browser. Try a current version of Chrome, Safari or Firefox.");
    worker.onmessage = ({ data }) => {
      if (data.type === "ready") { if (running) state.textContent = "Asking mainnet"; }
      else if (data.type === "broken") { console.error(data.text); fail("Ruby did not finish loading. Check your connection and press Run again."); }
      else if (data.type === "out") { printed = (printed + data.text).slice(-60000); output.textContent = printed; }
      else if (data.type === "done") {
        busy(false);
        output.classList.toggle("bad", !data.ok);
        state.textContent = data.ok ? `Done in ${(data.ms / 1000).toFixed(1)} seconds` : "Stopped by an error";
        if (!printed) output.textContent = "It ran and printed nothing. Use puts to show something.";
      }
    };
  };
  const drop = () => { worker?.terminate(); worker = null; };
  const fail = (text) => { drop(); busy(false); state.textContent = ""; show(text, true); };
  const stop = () => { drop(); busy(false); state.textContent = "Stopped"; };
  const go = () => {
    if (running) return stop();
    const first = !worker;
    if (first) start();
    show("");
    busy(true);
    state.textContent = first ? "Loading Ruby, 5 MB the first time" : "Asking mainnet";
    worker.postMessage(code.value);
  };
  const jump = (index) => {
    pick(index);
    $("bench").scrollIntoView({ block: "start" });
    go();
  };

  EXAMPLES.forEach(([name], index) => {
    const tab = document.createElement("button");
    tab.type = "button";
    tab.textContent = name;
    tab.onclick = () => { pick(index); tab.scrollIntoView({ block: "nearest", inline: "nearest" }); };
    $("tabs").append(tab);
  });
  code.oninput = draw;
  code.onscroll = () => { paint.style.transform = `translate(${-code.scrollLeft}px,${-code.scrollTop}px)`; };
  // Tab leaves the editor as usual, so keyboard users are never trapped in it.
  code.onkeydown = (event) => { if ((event.metaKey || event.ctrlKey) && event.key === "Enter") { event.preventDefault(); if (!running) go(); } };
  run.onclick = go;
  reset.onclick = () => { code.value = EXAMPLES[current][2]; draw(); code.focus(); };
  $("hero-run").onclick = () => { if (!running) { $("bench").scrollIntoView({ block: "nearest" }); go(); } };
  $("prove").onclick = () => jump(1);
  pick(0);
}
