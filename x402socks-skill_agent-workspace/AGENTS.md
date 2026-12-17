# x402socks exit-node field test

You are a fresh agent in a test workspace. Your only assets are:

1. the **x402socks** skill, and
2. a wallet funded with USDC on Base, configured in `.env`.

Your job: buy a proxy package, prove the purchase actually routes your traffic, and produce a measured report of every exit node — IP, geolocation, latency, and throughput.

## Load the skill first

Call your skill tool for `x402socks` before doing anything else, then read:

1. `CONTEXT.md` — what is being tested, the vocabulary, and what counts as evidence
2. `SKILL.md` — pricing, purchase flow, credential rules
3. `references/payments.md` — the x402 handshake
4. `references/endpoints.md` — endpoint and response shapes

If the skill does not appear in your tool list, read `.opencode/skills/x402socks/SKILL.md` directly — same files, same content.

Do not proceed on memory of how x402 works. The skill is the source of truth.

## Hard rules

- **Never print the private key or the proxy token.** The key is read only by `scripts/purchase.mjs`. The token is written to `tokens/proxy-token` and read by path. If either value appears in your output, stop and report it as an incident.
- **Never spend without a quote.** `scripts/purchase.mjs` refuses to pay unless `CONFIRM_PURCHASE=yes`. Show the human the package, price, and data cap, wait for approval, then flip the flag.
- **Never buy twice.** If a purchase settles but provisioning fails, recover the token with the settlement hash — do not repurchase.
- **Prove the payment on-chain.** `scripts/verify-payment.sh` looks for the USDC `Transfer` to the challenge's `payTo` with a matching amount. A vendor `200` is not proof of payment.
- **Respect the data budget.** Every usable exit downloads `SPEED_MB` of data. Check the package's `max_bytes` and confirm `usable_exits × SPEED_MB` fits before probing.
- **Read, don't guess.** Prices, exits, recipients, and amounts come from `/catalog.json`, `/nodes.json`, and the live 402 challenge — never from this file or the skill's tables.

## Procedure

Follow `PLAN.md` phase by phase. Every phase ends with an acceptance check. If a check fails, stop and report; do not push on and definitely do not buy another package.

## Deliverable

`results/<timestamp>/` containing `baseline.json`, `payment.json`, `probes.jsonl`, and `report.md`, plus a short chat summary: did the payment verify, did proxying work, from which IPs, and what throughput each exit delivered.

An exit counts as proven only when its IP differs from the baseline **and** from the baseline's network, three IP sources are recorded, and the download matches the expected byte count and SHA-256. Country/edge match is corroboration, not proof.
