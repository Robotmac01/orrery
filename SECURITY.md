# Security

## What it guarantees

- Secret keys are never printed, logged or placed in an error message.
- Signatures include the network, so one made elsewhere is useless on mainnet.
- Each node is asked which network it serves before its answers are used.
- Data from the network is read with limits on length and depth. Leftover bytes, bad padding and unknown values are refused.
- A transaction that may have been accepted is never reported as failed.
- Money is not sent without a memo to an account that publishes that it needs one (SEP-29). Not every exchange publishes this.
- Permissions use the format that ties a signature to one address (CAP-71), and expire after 100 ledgers.

## Sign in (SEP-10)

- Before a visitor signs, every rule of the challenge is checked. One that could move money, or was made for another
  website, account or network, is refused.
- A website gives one token per challenge, and only when enough of the account's own signers have signed. If the account
  cannot be looked up, nobody gets in.
- Used challenges are remembered inside one process. With several, pass `used:` something they share.
- Tokens are signed with HS256. Keep `token_secret` out of your code, and keep no money in the server's key.
- Domain names are checked before they are looked up, but the lookup itself is left to your system.

## Payment links and statements

- Reading a payment link proves nothing about who made it. Only `verify` does, by asking the website the link names.
- Links that repeat a field, or hold anything after the signature, are refused.
- Anyone can send a memo to an account. In a CSV file, one that a spreadsheet could run as a formula is made plain text.

## What you still trust

- **The node.** It could hide or delay information. It cannot forge your signature. A dishonest node could simulate a
  call wrongly, so for large sums check `call.transaction` before signing, or use your own node.
- **The contract.** Orrery shows what a contract says about itself. It does not judge whether the contract is honest.

## The website

It only reads. Its node address refuses to send transactions. It keeps no accounts and no cookies. New versions are
accepted only from this repository's `site.yml` workflow on `main`, proven by a token GitHub signs for each run.
Anyone who can push to `main` can therefore change the site.

## Not done

No outside audit, including of sign in. `rake crosscheck` uses the official JavaScript SDK, whose `axios` dependency has open advisories. It is
used only for testing and is not part of the package or the website. No fuzzing beyond the random values in `tools/crosscheck`.

Want to review it? [docs/AUDIT-SCOPE.md](docs/AUDIT-SCOPE.md) says where to look first.

## Reporting a problem

Use **Report a vulnerability** on the repository's Security tab. Only the maintainer sees it. Please do not open a
public issue for a security problem.
