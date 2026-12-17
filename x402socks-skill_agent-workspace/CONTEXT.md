# Context: what this workspace is testing

Read this before `PLAN.md`. It exists so you don't have to infer intent from scripts.

## The vendor

`x402socks.com` sells anonymous SOCKS5 egress to agents. You pay in USDC on **Base mainnet** using the **x402** protocol: an HTTP request returns `402 Payment Required` with a machine-readable price, you sign a payment authorization, and retry. There is no account, no email, no signup.

## x402 in one paragraph

x402 revives HTTP 402. A paid resource answers `402` with a base64 `PAYMENT-REQUIRED` header describing what it accepts: network (`eip155:8453`), asset (USDC), recipient, amount in **atomic units** (6 decimals — `1000000` = $1.00), and a timeout. The client signs an **EIP-3009** `TransferWithAuthorization` — a gasless, replay-limited USDC authorization — and resends the request with `PAYMENT-SIGNATURE`. A facilitator broadcasts it. The buyer never needs ETH for gas; they only need USDC.

The skill's `references/payments.md` has the full flow. `@x402/fetch` implements it; `scripts/purchase.mjs` wraps that.

## The test

Prove the product works end to end, with evidence a skeptic could check:

1. Before buying, the machine's **direct** IP is recorded. That is the baseline.
2. A package is purchased. A **token** comes back, used as both SOCKS5 username and password.
3. Every usable **exit node** is probed. Each must show an IP **different from the baseline**, in the country the node advertises, and must carry a real file transfer.
4. The payment itself is verified on-chain, so "I paid" is not taken on trust.

## Vocabulary

| Term | Meaning |
| --- | --- |
| **baseline** | Direct egress IP, recorded before any proxy is involved |
| **exit node** | A proxy endpoint (`us-central1`, `eu-north1`, …) with its own egress IP |
| **token** | The one-time credential from a purchase; both SOCKS5 username and password |
| **entitlement** | What the package allows: duration, data cap, concurrent sessions |
| **atomic units** | USDC amounts with 6 decimals, as strings, from the 402 challenge |
| **settlement** | The on-chain transaction that actually moved the USDC |

## What counts as evidence

| Claim | Evidence | Weak substitute |
| --- | --- | --- |
| "I bought access" | settlement tx with a USDC `Transfer` to the challenge's `payTo` | the vendor said 200 |
| "Traffic went through the proxy" | exit IP ≠ baseline IP, from independent sources | curl exited 0 |
| "The exit is where it says" | geolocation country/edge matches the node's region | hostname contains `eu` |
| "The transfer worked" | expected byte count **and** SHA-256 of the payload | bytes > 0 |

Three independent IP sources are used per exit (`ipinfo.io`, `ifconfig.co`, Cloudflare's `cdn-cgi/trace`) precisely because any single geolocation provider can be wrong or stale. Agreement between them is corroboration; disagreement is a finding to report, not something to hide.

## Ground truth you must not assume

- **The node list changes.** Read `/nodes.json`; filter `disabled == false` and `health == "healthy"`.
- **Prices change.** Read `/catalog.json`.
- **The 402 challenge is authoritative** for network, asset, recipient, and amount. Never reuse a cached one.
- **The test package may be invisible** in `/catalog.json` if it is internal-visibility. The operator supplies `TEST_PACKAGE_ID`; use it even if it isn't listed.

## Wallet and RPC

- The key lives only in `.env` (`EVM_PRIVATE_KEY`), never in a command line or a log.
- Signing needs **no RPC**. Verifying the payment does, and only public endpoints are used — `BASE_RPC_URL` defaults to `https://base-rpc.publicnode.com`, with `https://mainnet.base.org` as fallback. No API keys.
- `scripts/wallet.mjs` reads the public RPC to print the address and USDC balance. It is read-only.

## What failure looks like

- Exit IP equals baseline → the proxy is not proxying. That is the headline failure.
- 402 persists after a correctly signed retry → the challenge changed or the authorization is stale (300 s).
- `502` after a payment → **settled but not provisioned**. Recover with the tx hash; never pay twice.
- Download size or hash mismatches across exits on the same mirror → corruption or truncation, not just slowness.
