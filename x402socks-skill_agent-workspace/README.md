# x402socks agent workspace

A scratch workspace for field-testing the [x402socks skill](../x402socks-skill) with a real funded wallet. Start an agent here and it will buy a proxy package, prove the routing works, and measure every exit node.

Not part of the product. Nothing here is published; `results/` and `tokens/` are gitignored.

## Requirements

`node` ≥ 22, `curl`, `jq`, `python3`, and [`cast`](https://book.getfoundry.sh/) (Foundry) for on-chain verification. No API keys — Base RPCs are public.

## Setup

```bash
cd /Users/tvpl/_Private/Projects/x402socks.com/agent-workspace

cp .env.example .env
$EDITOR .env                       # EVM_PRIVATE_KEY + TEST_PACKAGE_ID
chmod 600 .env

npm install                        # @x402/fetch, @x402/evm, viem

node scripts/wallet.mjs            # prints address + Base USDC balance; exit 3 if under $1
```

The skill is already wired in via `.opencode/skills/x402socks`, a symlink to `../x402socks-skill/skills/x402socks`. Edit the skill once and this workspace sees the change — no copying, so a test run always exercises the current version.

## Run

```bash
opencode
```

`AGENTS.md` loads automatically and briefs the agent. It will ask you to confirm the price before spending. If you'd rather drive it manually, `PLAN.md` is the full procedure.

Phases that need no wallet and no money:

```bash
./scripts/preflight.sh                 # baseline IP, service health, catalog
```

## What you get

```
results/<timestamp>/
├── baseline.json     direct egress (IP, country, AS), recorded before any purchase
├── catalog.json      snapshot of prices and caps at run time
├── nodes.json        exit fleet at run time
├── payment.json      on-chain proof: USDC Transfer to payTo, amount match
├── probes.jsonl      one line per exit: 3 IP sources, geo, latency, bytes, SHA-256
└── report.md         table + PASS / PARTIAL / FAIL verdict
```

`results/LATEST` points at the most recent run. The purchase also writes `tokens/settlement.json` (package, amount, recipient, tx hash).

## Guardrails

- `scripts/purchase.mjs` prints the live 402 quote and refuses to spend unless `CONFIRM_PURCHASE=yes`. `MAX_USDC` is a hard ceiling.
- The token is written to `tokens/proxy-token` at mode `0600` and never printed.
- `scripts/verify-payment.sh` independently checks the settlement transaction with `cast` against a public Base RPC — no API key, no private key.
- `.env`, `tokens/`, `results/`, and `node_modules/` are gitignored.
- Data budget: one download per usable exit, so budget `usable_exits × SPEED_MB`. Eight exits at 100 MB is ~800 MB — set `SPEED_MB=10` when testing against a 1 GB package.

## Cleanup

```bash
# rotate so the token in tokens/ is dead
X402SOCKS_TOKEN="$(<tokens/proxy-token)" \
  .opencode/skills/x402socks/scripts/x402socks.sh rotate

rm -rf tokens/proxy-token results/
```

## Files

| Path | Purpose |
| --- | --- |
| `AGENTS.md` | brief auto-loaded by the agent |
| `CONTEXT.md` | x402 primer, vocabulary, evidence taxonomy |
| `PLAN.md` | phase-by-phase procedure and acceptance checks |
| `scripts/preflight.sh` | tools, proxy env, baseline IP, health, catalog |
| `scripts/purchase.mjs` | x402 purchase with quote-and-confirm guardrail |
| `scripts/wallet.mjs` | prints wallet address and Base USDC balance |
| `scripts/verify-payment.sh` | proves the settlement tx on-chain with `cast` |
| `scripts/probe.sh` | per-exit 3-source IP, geo, latency, throughput + SHA-256 |
| `scripts/report.py` | builds `report.md` |
| `.opencode/skills/x402socks` | symlink to the skill |
