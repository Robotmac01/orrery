# Audit scope

For anyone reviewing Orrery's security, paid or not. No outside review has been done yet.
[SECURITY.md](../SECURITY.md) lists what the package promises and what it leaves to you.

- **Version:** 0.4.1. Agree on an exact commit before starting.
- **Language:** Ruby 3.1 and newer. No compiled code of its own. Signing uses Ruby's OpenSSL.
- **Size:** about 4,600 lines in `lib`, of which about 1,200 are in the first group below.

## Look here first

| File | Lines | What must hold |
|---|---|---|
| `lib/orrery/keypair.rb` | 90 | Secret keys stay out of output and errors. Signing and checking are correct. |
| `lib/orrery/strkey.rb` | 108 | A mistyped or altered address is refused. |
| `lib/orrery/auth.rb` | 63 | A permission can be used only by the right address, for the right call, until it expires. |
| `lib/orrery/transaction.rb` | 260 | What is signed is what was asked for, on the right network. |
| `lib/orrery/web_auth.rb` | 358 | Nobody signs in as someone else. A challenge can never move money. |
| `lib/orrery/payment_link.rb` | 214 | `verify` names a website only if that website signed the exact link. |
| `lib/orrery/stellar_toml.rb`, `http.rb` | 97 | A stranger's domain name cannot be used to reach private machines. |

## Then

| File | Lines | What must hold |
|---|---|---|
| `lib/orrery/xdr/codec.rb` | 430 | Hostile data cannot crash the program, use up its memory or be read two ways. |
| `lib/orrery/client.rb`, `contract.rb` | 485 | A transaction is sent once, and an unknown outcome is never called a failure. |
| `lib/orrery/horizon.rb`, `rpc.rb` | 443 | A bad answer from a node is refused. The memo check cannot be skipped by accident. |
| `lib/orrery/amount.rb`, `asset.rb` | 160 | Amounts are exact. An asset always keeps its issuer. |
| `lib/orrery/statement.rb` | 102 | A memo cannot run as a formula in a spreadsheet. |
| `examples/checkout.rb` | | An order counts as paid only with the right asset, issuer, amount and memo. |

`lib/orrery/xdr/generated.rb` is written by `tools/generate_xdr.rb` from Stellar's own definitions. Check the generator.

## Questions worth answering

1. A domain name is checked as text, then looked up. Can one that points to a private address do harm on a server that
   calls `PaymentLink#verify`, or that accepts client domains at sign in?
2. Used sign in challenges are remembered in one process. Is that clear enough to someone running several?
3. Can a dishonest node make a call look different from what is signed?
4. Can any error, log line or `inspect` show a secret key or the token secret?
5. Do the limits on size and depth hold for every kind of data?

## Not included

The website, its hosting, the video, Stellar itself, and the contracts people call.
The packages Orrery installs are in scope only for how it uses them.

## Checks that exist

- `rake test`: unit tests, on every supported Ruby version.
- `rake crosscheck`: data types, transactions and signatures compared with the JavaScript SDK, and data types with Python.
- `rake live`: reads from Stellar mainnet.
- CodeQL on every push to `main`, every pull request and every week. A scan is not an audit.

## Reporting

Report privately, as [SECURITY.md](../SECURITY.md) explains. With permission, the finished report will be published here,
including anything left unfixed.
