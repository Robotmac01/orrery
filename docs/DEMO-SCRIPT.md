# Video script

The finished video is `orrery.mp4`, 75 seconds long. The voice is computer generated and the music was made for it.
The results on screen came from the live site on Stellar mainnet on December 23, 2026, and the comparison output from
a real run.

| Time | On screen | Voice |
| --- | --- | --- |
| 0:00 | RubyGems page for `stellar-sdk` | Ruby developers could not call Stellar's smart contracts. The last package came out in 2022, before those contracts existed on mainnet. |
| 0:09 | Name | This is Orrery. |
| 0:11 | Read a token | This is the live site, on mainnet. It asks the USDC contract about itself. |
| 0:17 | Its result | The answer takes under a second. Every function comes from the contract. Nothing was set up by hand. |
| 0:24 | Prove it | Now a harder test. It takes twenty transactions strangers just sent, and rebuilds them. |
| 0:30 | Its result | All twenty hashes match. One was signed by a different key, and Orrery says so. |
| 0:36 | Explore contracts | It also works with contracts it has never seen. Here are three in use right now, each described. |
| 0:43 | Get a clear error | Now ask for more money than an account has. Nothing is sent. You get the reason, not a number. |
| 0:50 | Output of `rake crosscheck` | Every value is compared with Stellar's own JavaScript toolkit, to the last byte. |
| 0:55 | Safety rules | Mistakes should not cost money. Reading cannot pass for paying, amounts are exact, silence is not failure, and fees have a ceiling. |
| 1:06 | Install line and links | Orrery is free and open source. Type gem install orrery, and start. |
