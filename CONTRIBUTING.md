# Contributing

## Wanted: a second maintainer

Orrery has one maintainer today. That is a risk for anyone who depends on it, so a second one is wanted.

It suits someone who writes Ruby regularly and has used Stellar, or wants to learn it. The work is:

- Reviewing changes before they are released
- Watching the Monday check against mainnet, and fixing what it finds
- Updating the data types when Stellar upgrades its protocol
- Answering issues

It is unpaid today. If the project receives an award, how it is shared will be agreed in writing first.

To start, send one useful change, then open an issue titled "Maintainer".

## Making a change

```
bundle install    # once
rake test         # no network
rake live         # reads mainnet, needs no key
rake crosscheck   # compares with the official JavaScript SDK, needs Node 22
```

- A fix comes with a test that fails without it.
- Do not edit `lib/orrery/xdr/generated.rb`. Change `tools/generate_xdr.rb`, then run `rake xdr`.
- A new dependency needs a strong reason. All of them together must stay under 30 MB, which is checked on every push.
- Never put a secret key in an issue, a test or a commit.

## Good first changes

- SEP-45 sign in, for smart wallets
- SEP-24 deposits and withdrawals, on top of `Orrery::WebAuth`
- Signing for smart wallets with delegated signers (CAP-71)
- The memo check for exchange accounts (SEP-29)
- Federation addresses (SEP-2)
- A complete Rails example
