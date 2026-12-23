# Changes

## 0.2.0

- `Orrery::Horizon`: history, accounts, payments, order books, paths and sending, with pages that lead on to the next.
- `Orrery::WebAuth`: sign in with a Stellar account (SEP-10), for visitors and for websites.
- `Orrery::StellarToml`: the file a service publishes about itself (SEP-1).
- A node that says it is too busy is passed over, and the next one is asked.
- Two packages are now needed: `jwt` and `tomlrb`.

## 0.1.0

First version: addresses, keys, every Stellar data type, 25 operations, contract
calls, permissions from other accounts, events, and named contract errors.
