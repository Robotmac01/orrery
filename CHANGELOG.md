# Changes

## Not released yet

- On Ruby 3.1, a dishonest Horizon server could keep a program busy with a very long page link. Found by CodeQL.

## 0.4.0

- Money is no longer sent to an account that asks for a memo when there is none (SEP-29). `submit` raises
  `Orrery::MemoRequired` before anything is sent. Pass `check_memo: false` to send it anyway.

## 0.3.0

- `Orrery::PaymentLink`: links and QR codes that Stellar wallets open to pay you (SEP-7), with signing and checking.
- `Orrery::Horizon#statement`: what an account received and sent in a period, with exact totals and a CSV file for spreadsheets.
- Three packages more: `rqrcode`, with the two it brings, and `csv`, which newer Rubies no longer load on their own. Seven in all.

## 0.2.0

- `Orrery::Horizon`: history, accounts, payments, order books, paths and sending, with pages that lead on to the next.
- `Orrery::WebAuth`: sign in with a Stellar account (SEP-10), for visitors and for websites.
- `Orrery::StellarToml`: the file a service publishes about itself (SEP-1).
- A node that says it is too busy is passed over, and the next one is asked.
- Two packages are now needed: `jwt` and `tomlrb`.

## 0.1.0

First version: addresses, keys, every Stellar data type, 25 operations, contract
calls, permissions from other accounts, events, and named contract errors.
