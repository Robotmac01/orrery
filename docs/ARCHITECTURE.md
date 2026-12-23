# How it works

```
your code -> Client -> Contract -> Spec      what the contract accepts
                    -> Transaction -> XDR    the bytes that are signed
                    -> RPC -> node 1, node 2, node 3
```

## Reading a contract

1. `getLedgerEntries` returns the contract's record, which names its code.
2. A second request returns the code. The `contractspecv0` section inside it lists functions, types and errors.
3. `Spec` turns Ruby values into the exact types that function takes.
4. `simulateTransaction` runs the call. The result comes back through the same types.
5. If the simulation shows a change, `read` raises instead of returning.

## Calling a contract

1. `prepare` simulates the call and keeps the result, the cost and the permissions it needs.
2. `waiting_for` lists other people who must agree. `authorize` signs for one of them.
3. With such signatures in place, the call is simulated again so the cost covers checking them.
4. `transaction` fetches the sequence number and builds the final bytes.
5. `submit` signs, sends, and asks once a second until the network decides.

## When a node goes quiet

Sending the same signed transaction twice is harmless, so the next node is tried. If that node says the sequence
number is used, the first may have accepted it, so the hash is looked up before anything is reported. With no answer
in time, `OutcomeUnknown` is raised.

## Following a protocol upgrade

Replace the files in `xdr/`, run `rake xdr`, then `rake crosscheck`.

## The website

GitHub builds `site/` and sends each file to a Cloudflare Worker (`site/worker.js`), which stores it. The page loads
Ruby compiled for browsers, then this SDK. Only two parts are swapped: `net/http`, which browsers do not have, and
`json`, which is left out to keep the download small. Both are in `site/src/browser.rb` and `run.rb`.

Who can see what: code typed on the page stays in the browser. The Worker passes each question to a node and does not
store it, but the nodes, like any server, see what is asked. One address may send 120 questions a minute.

Changing `worker.js` itself needs `npx wrangler deploy` in `site/`.
