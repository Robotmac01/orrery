# Orrery

A Ruby toolkit for the Stellar network. It calls smart contracts, builds and signs transactions, and follows events.

Live: https://orrery.mobin-api.workers.dev (runs this code in your browser, on mainnet)  
Video: https://orrery.mobin-api.workers.dev/video (75 seconds)  
Award category: SDKs

[![Watch the Orrery video, 75 seconds](docs/video.png)](https://orrery.mobin-api.workers.dev/video)

## Check it yourself

| Claim | How to see it |
| --- | --- |
| It works on mainnet | Open the site and press **Run this code** |
| Its bytes, hashes and signatures are right | On the site, press **Check real transactions now** |
| It matches the official JavaScript SDK | `rake crosscheck` (needs Node 22) |
| It also matches the Python SDK, on every push | The `crosscheck` job in [checks](https://github.com/Robotmac01/orrery/actions/workflows/ci.yml) |
| It rebuilds what people really sent | `rake live` |

## For reviewers

1. Open the site and run the first example.
2. Change the code. For example, replace `:symbol` with `:name`. Run it again.
3. Open **Get a clear error** and run it.
4. Clone the repository and run `rake test`. It needs only `rake` and `minitest`, which come with most Ruby installs.
5. Run `rake live`. It needs no key and no money.

## The problem

Contracts reached Stellar mainnet in February 2024. The existing Ruby package, `stellar-sdk`, was last released in
May 2022, so Ruby programs cannot call them. It still has over 236,000 downloads, and Ruby is missing from
[Stellar's list of SDKs](https://developers.stellar.org/docs/tools/sdks/client-sdks).

## Use it

```
gem install orrery
```

```ruby
require "orrery"

stellar = Orrery::Client.new
usdc = stellar.asset_contract("USDC:GA5ZSEJYB37JRC5AVCIA5MOP4RHTM335X2KGX3IHOJAPP5RE34K4KZVN")

puts usdc.functions                      # every function, with its types
usdc.read(:decimals)                     # => 7

key  = Orrery::KeyPair.from_secret(ENV.fetch("STELLAR_SECRET"))
call = usdc.prepare(:transfer, { from: key.address, to: "G...", amount: 5_000_000 }, source: key.address)
call.resource_fee                        # known before anything is sent
call.submit(key)
```

The package is a 62 KB download with no dependencies, and loads in about 16 ms.

More in the [guide](https://orrery.mobin-api.workers.dev/guide).

## Features

| Feature | File |
| --- | --- |
| Contract calls with functions and types read from the contract | `lib/orrery/contract.rb`, `spec.rb` |
| Approvals from other accounts | `lib/orrery/auth.rb` |
| 25 operations, memos, fee bumps, time limits | `lib/orrery/operations.rb`, `transaction.rb` |
| Failures explained in plain words | `lib/orrery/receipt.rb`, `errors.rb` |
| Several nodes, each checked to be on the right network | `lib/orrery/rpc.rb` |
| Every ledger, transaction and contract data type | `lib/orrery/xdr/` |

## How Stellar is used

- `simulateTransaction` checks and prices every contract call, and returns what must be signed: `contract.rb`
- `getLedgerEntries` reads accounts, balances and contract code: `client.rb`
- `sendTransaction` and `getTransaction` send and confirm: `client.rb`
- `getEvents` and `getTransactions` follow the network: `client.rb`
- `getFeeStats` picks a fair fee: `client.rb`
- The `contractspecv0` section of a contract's code supplies its interface: `spec.rb`
- The data types are generated from Stellar's own definition files: `tools/generate_xdr.rb`

## What runs where

```
Your program                         The website
  your Ruby code                       your browser: Ruby and Orrery, compiled for the web
  Orrery, keys stay here                    |
       |                               Cloudflare Worker: passes reads on, refuses to send
       |                                    |
       +--------> Stellar RPC nodes, mainnet <+
```

## What is finished

| Part | State |
| --- | --- |
| Reading contracts, events, accounts | Done, tested on mainnet |
| Building and signing transactions | Done, identical to the official SDKs |
| Sending transactions | Done. On mainnet it has been tested up to the network's reply. No funded transaction has been sent yet |
| Horizon API, SEP-10 and SEP-45 sign in | Not started |
| Delegated approvals (CAP-71) | Can be read, not signed |
| RubyGems release | 0.1.0, first version |

## Tests

`rake test` covers signing against the published standard, address checks, hostile data, retries, timeouts, nodes on
the wrong network and refused calls. It uses a scripted node to cause those failures. `rake crosscheck` compares 386
data types and 202 transactions, hashes, signatures and addresses with the JavaScript SDK. `rake live` uses mainnet
only. All three run on GitHub, on Ruby 3.1 to 4.0.

## Layout

```
lib/     the toolkit
xdr/     Stellar's data definitions, unchanged
tools/   the type generator and the comparison with other SDKs
test/    tests, and test/live for mainnet
examples/ a first real payment, step by step
site/    the website, published to Cloudflare by GitHub
docs/    how it works, video, demo script, submission
```

Help is welcome, and a second maintainer is wanted: see [CONTRIBUTING.md](CONTRIBUTING.md).

## Credits

Built by INDUSTRIALIST with help from Claude. Data definitions and the asset contract interface are from the
Stellar Development Foundation, Apache 2.0 (see `NOTICE`). Page layout studied from [val.town](https://val.town).
Not affiliated with or endorsed by the Stellar Development Foundation. MIT license.
