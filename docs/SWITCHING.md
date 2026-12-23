# Switching from stellar-sdk

The `stellar-sdk` gem was last released in May 2022. Orrery covers the same ground, and adds smart contracts.
Both can be installed at once, because they use different names, so you can move one part at a time.

## Three things that behave differently

1. **Mainnet is the default.** `stellar-sdk` starts on the test network's passphrase. Pass
   `network: Orrery::Network::TESTNET` while you try things out.
2. **Transactions expire after five minutes.** Before, `send_payment` made transactions that never expired.
   Pass `valid_for: nil` to keep that.
3. **The memo check for exchanges is not done for you.** `stellar-sdk` refuses to pay an account that says it
   requires a memo (SEP-29) when you gave none. Orrery does not check this yet, so ask for the memo yourself.

## The same thing in both

| With stellar-sdk | With Orrery |
| --- | --- |
| `Stellar::KeyPair.random` | `Orrery::KeyPair.random` |
| `Stellar::KeyPair.from_seed("S...")` | `Orrery::KeyPair.from_secret("S...")` |
| `key.address`, `key.seed` | `key.address`, `key.secret` |
| `Stellar.default_network = Stellar::Networks::PUBLIC` | Not needed |
| `Stellar::Horizon::Client.default` | `Orrery::Horizon.new` for history, `Orrery::Client.new` for the rest |
| `client.account_info(address).sequence` | `stellar.account(address).sequence`, though you rarely need it |
| `client.transactions(account: account)` | `horizon.transactions(account: address)` |
| `page.next_page` | `page.next`, or `page.all` for every page |
| `Stellar::Asset.alphanum4("USD", issuer)` | `"USD:G..."` |
| `Stellar::Operation.change_trust(line: asset)` | `t.change_trust(asset: "USD:G...")` |
| `Stellar::TransactionEnvelope.from_xdr(text, :base64)`, `to_xdr(:base64)` | `Orrery::Transaction.from_base64`, `to_base64` |
| `Stellar::SEP10.build_challenge_tx` and `verify_challenge_tx_threshold` | `Orrery::WebAuth::Server`, with `challenge`, `token` and `verify` |

## A payment

Before:

```ruby
Stellar.default_network = Stellar::Networks::PUBLIC
client = Stellar::Horizon::Client.default
sequence = client.account_info(from.address).sequence.to_i

tx = Stellar::TransactionBuilder.new(source_account: from, sequence_number: sequence + 1)
       .add_operation(Stellar::Operation.payment(destination: to, amount: [:native, 100]))
       .set_timeout(600).build
client.horizon.transactions._post(tx: tx.to_envelope(from).to_xdr(:base64))
```

After:

```ruby
stellar = Orrery::Client.new
tx = stellar.transaction(from.address) { |t| t.payment(to: "G...", amount: "100") }
stellar.submit(tx.sign(from))
```

Amounts are text, such as `"0.1"`. Decimal numbers like `0.1` are refused, because they lose small amounts.

## Not covered yet

- Federation addresses, such as `name*example.com`
- The SEP-29 memo check described above

Something else missing? [Open an issue](https://github.com/Robotmac01/orrery/issues) and say what you use today.
