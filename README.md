# Orrery

A Ruby toolkit for the Stellar network. It calls smart contracts, builds and signs transactions,
follows events, reads history, signs people in, and makes payment links with QR codes.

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
| It also matches the Python SDK | The `crosscheck` job in [checks](https://github.com/Robotmac01/orrery/actions/workflows/ci.yml), on every push |
| It rebuilds what people really sent | `rake live` |

## For reviewers

1. Open the site and run the first example.
2. Change the code. For example, replace `:symbol` with `:name`. Run it again.
3. Open **Get a clear error** and run it.
4. Clone the repository, then run `bundle install` and `rake test`.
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

# Years of history, which nodes drop after a week
Orrery::Horizon.new.payments(account: "G...").all.first(500)

# A QR code that wallets scan to pay you
File.binwrite("pay.png", Orrery::PaymentLink.new(to: "G...", amount: "10.5", memo: "Invoice 42").png)

# Sign in to a service with SEP-10
token = Orrery::WebAuth.at("example.com").sign_in(key)

# Or let people sign in to yours
auth = Orrery::WebAuth::Server.new(key: key, home_domain: "example.com", token_secret: ENV.fetch("TOKEN_SECRET"))
auth.challenge(params[:account])         # they sign this
auth.token(params[:transaction])         # and get a token
```

It installs seven small Ruby packages, about 5 MB in all: `jwt`, `base64`, `tomlrb`, `csv`, `rqrcode`, `rqrcode_core` and
`chunky_png`. Nothing has to be compiled. More in the [guide](https://orrery.mobin-api.workers.dev/guide).

**Take payments:** [a small shop](examples/checkout.rb) you can run in a minute. **Using `stellar-sdk` today?** See [how to switch](docs/SWITCHING.md).

## Features

| Feature | File |
| --- | --- |
| Contract calls with functions and types read from the contract | `lib/orrery/contract.rb`, `spec.rb` |
| Approvals from other accounts | `lib/orrery/auth.rb` |
| 25 operations, memos, fee bumps, time limits | `lib/orrery/operations.rb`, `transaction.rb` |
| History, order books, paths and sending through Horizon | `lib/orrery/horizon.rb` |
| Sign in with SEP-10, as a visitor or as a website | `lib/orrery/web_auth.rb` |
| Payment links and QR codes, signed and checked (SEP-7) | `lib/orrery/payment_link.rb` |
| Account statements for spreadsheets | `lib/orrery/statement.rb` |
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
- Horizon serves history, order books and paths: `horizon.rb`
- SEP-10 and SEP-1 sign people in: `web_auth.rb`, `stellar_toml.rb`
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
| Horizon API and SEP-10 sign in | Done, tested on mainnet and against the JavaScript SDK |
| Payment links, QR codes and statements | Done. Links and QR codes checked with JavaScript libraries, not yet with a wallet on a phone |
| SEP-45 sign in, for smart wallets | Not started |
| Delegated approvals (CAP-71) | Can be read, not signed |
| RubyGems release | 0.3.0 |

## Tests

`rake test` covers signing against the published standard, address checks, hostile data, retries, timeouts, nodes on
the wrong network and refused calls. It uses a scripted node to cause those failures. `rake crosscheck` compares 386
data types, 202 transactions, hashes, signatures and addresses, 21 sign ins and 6 payment links with the JavaScript SDK. `rake live` uses mainnet
only. All three run on GitHub, on Ruby 3.1 to 4.0.

## Layout

```
lib/     the toolkit
xdr/     Stellar's data definitions, unchanged
tools/   the type generator and the comparison with other SDKs
test/    tests, and test/live for mainnet
examples/ a small shop, and a first real payment
site/    the website, published to Cloudflare by GitHub
docs/    how it works, video, demo script, submission
```

Help is welcome, and a second maintainer is wanted: see [CONTRIBUTING.md](CONTRIBUTING.md).

## Credits

Built by INDUSTRIALIST with help from Claude. Data definitions and the asset contract interface are from the
Stellar Development Foundation, Apache 2.0 (see `NOTICE`). Page layout studied from [val.town](https://val.town).
Not affiliated with or endorsed by the Stellar Development Foundation. MIT license.
