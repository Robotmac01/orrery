# Security

## What it guarantees

- Secret keys are never printed, logged or placed in an error message.
- Signatures include the network, so one made elsewhere is useless on mainnet.
- Each node is asked which network it serves before its answers are used.
- Data from the network is read with limits on length and depth. Leftover bytes, bad padding and unknown values are refused.
- A transaction that may have been accepted is never reported as failed.
- Permissions use the format that ties a signature to one address (CAP-71), and expire after 100 ledgers.

## What you still trust

- **The node.** It could hide or delay information. It cannot forge your signature. A dishonest node could simulate a
  call wrongly, so for large sums check `call.transaction` before signing, or use your own node.
- **The contract.** Orrery shows what a contract says about itself. It does not judge whether the contract is honest.

## The website

It only reads. Its node address refuses to send transactions. It keeps no accounts and no cookies. New versions are
accepted only from this repository's `site.yml` workflow on `main`, proven by a token GitHub signs for each run.
Anyone who can push to `main` can therefore change the site.

## Not done

No outside audit. `rake crosscheck` uses the official JavaScript SDK, whose `axios` dependency has open advisories. It is
used only for testing and is not part of the package or the website. No fuzzing beyond the random values in `tools/crosscheck`.

## Reporting a problem

If the Security tab shows **Report a vulnerability**, use it. If not, open an issue that says only that you found a
security problem, with no details, and you will be given a private way to send them.
