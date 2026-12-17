# Plan: prove x402socks works, end to end

Eight phases. Each ends with an acceptance check; a failed check means **stop and report**, not improvise, and never buy a second package.

Estimated data: `usable_exits × SPEED_MB` (8 exits at 100 MB ≈ 800 MB). Estimated time: ~15 minutes plus confirmation waits. Confirm the test package's `max_bytes` covers it before probing.

---

## Phase 0 — Load the skill

```
skill({ name: "x402socks" })
```

Then read, in this order:

1. `CONTEXT.md` (workspace) — what is being tested and what counts as evidence
2. `references/payments.md` — the x402 handshake and recovery
3. `references/endpoints.md` — endpoint and response shapes

**Acceptance:** without guessing, you can state what the `time_6h` package costs, how the token authenticates to SOCKS5, and which header carries the payment.

---

## Phase 1 — Baseline: prove you are not already proxied

```bash
./scripts/preflight.sh
```

Records the direct egress IP, audits proxy environment variables, checks service health, and writes:

```
results/<timestamp>/baseline.json    direct IP, country, org (AS)
results/<timestamp>/nodes.json      live exit fleet
results/<timestamp>/catalog.json    prices and caps
results/LATEST                      path of this run
```

`baseline.json` is the control: every exit must later show a **different** IP and a **different network**.

**Acceptance:**
- `baseline.json` has `ip`, `country`, and `org`.
- The proxy-environment check reports `(none set)`.
- Usable exits ≥ 1.

> On CGNAT/mobile lines the baseline IP drifts between calls. That is normal. Record it, and don't treat small IP changes as a failure by themselves.

---

## Phase 2 — Identify the test package

The operator supplies a package reserved for tests. It may be missing from the public catalog if it is internal-visibility.

```bash
jq -r '.packages[] | "\(.id)  $\(.price_usd)  \(.max_bytes/1048576|floor)MB  \(.name)"' \
  "$(cat results/LATEST)/catalog.json"
echo "TEST_PACKAGE_ID=${TEST_PACKAGE_ID:-<unset>}"
```

- `TEST_PACKAGE_ID` set → use it, even if absent from the catalog.
- Unset → use an obvious test package from the catalog. If there is none, **stop and ask the operator.**

**Acceptance:** you have the ID, price, and `max_bytes`, and can state whether `usable_exits × SPEED_MB` fits the cap.

---

## Phase 3 — Buy it (quote, confirm, pay)

### 3a. Wallet check (read-only)

```bash
node scripts/wallet.mjs
```

Prints the address, Base USDC balance, and ETH gas balance. Exits `3` below 1 USDC. A purchase needs **USDC only** — EIP-3009 is relayed, so no ETH is required.

### 3b. Quote (spends nothing)

```bash
node scripts/purchase.mjs
```

Fetches the live 402 challenge and prints package, price in atomic USDC, network (`eip155:8453`), asset, recipient, and timeout. Exits `3` with `refusing to spend`.

Check the quote against `/catalog.json` and the skill. Show the human:

- package and what it entitles (time, data cap, concurrency)
- exact price
- expected data usage for the probe

**Wait for an explicit yes.**

### 3c. Pay

```bash
CONFIRM_PURCHASE=yes node scripts/purchase.mjs
```

Writes `tokens/proxy-token` (mode `0600`) and `tokens/settlement.json` with package, amount, asset, recipient, and the settlement transaction hash. It prints the account and tx hash, never the token or key.

### 3d. Validate the token

```bash
X402SOCKS_TOKEN="$(<tokens/proxy-token)" \
  .opencode/skills/x402socks/scripts/x402socks.sh validate
```

**Acceptance:**
- `tokens/proxy-token` exists, non-empty, mode `0600`.
- `validate` exits 0 and reports the token valid.
- `tokens/settlement.json` contains a `transaction` hash.
- No token or key appears in your transcript or in `results/`.

**If this fails:**
- `502` → payment settled, provisioning failed. **Do not pay again.** Recover with the tx hash per `references/payments.md`.
- `402` again after signing → the challenge expired or changed. Re-read the 402; never reuse the old one.
- Token invalid → recover, do not repurchase.

---

## Phase 4 — Prove the payment on-chain

```bash
./scripts/verify-payment.sh > "$(cat results/LATEST)/payment.json"
```

Uses `cast` against a public Base RPC (`BASE_RPC_URL`, default `https://base-rpc.publicnode.com`, auto-fallback to `https://mainnet.base.org`) to fetch the settlement receipt, find the USDC `Transfer` log to the challenge's `payTo`, and compare the amount in atomic units. It does not need a private key.

Exit `0` means `verified: true` in `payment.json`; exit `1` means the receipt exists but the transfer is missing or the amount differs.

**Acceptance:** `payment.json` shows `verified: true`, `payment_found: true`, `amount_matches: true`, and the recipient equals the `payTo` from the 402 challenge.

---

## Phase 5 — Probe every usable exit

```bash
./scripts/probe.sh
```

For each exit that is `disabled == false` and `health == "healthy"` in `/nodes.json`, it records through SOCKS5:

1. **Egress IP from three independent sources** — `ipinfo.io`, `ifconfig.co`, Cloudflare `cdn-cgi/trace`.
2. **Geolocation** — country, city, ASN/org, and Cloudflare edge (`colo`), plus whether the sources agree.
3. **Latency** — TCP connect and time-to-first-byte to the regional mirror.
4. **Throughput and integrity** — a ranged download with `http_code`, byte count checked against `Content-Length`/requested range, and a SHA-256 of the payload.

Regional mirrors: EU → `lon1-eri` (London), NA → `ymq1-bhs` (Montreal), APAC → `sin1-sgp` (Singapore).

Output: `results/<timestamp>/probes.jsonl`, one object per exit. The token is read from `tokens/proxy-token` and passed straight to curl; it is never printed.

**Acceptance:**
- One line per usable exit, each with a non-null `proxy_ip`.
- **Every `proxy_ip` differs from the baseline IP**, and the exit is not on the baseline's own AS/org (a CGNAT line can drift, so IP difference alone is not enough).
- `size_ok` is true and `sha256` is present on every exit.
- `http_code` is 200 or 206.

Country matching the advertised region is corroboration, not proof: geolocation databases disagree at the edges, and IP sources can disagree because of anycast, rate limiting, or CGNAT drift. Record disagreements; don't hide or fail on them alone.

If no exit returns an IP, the script exits `3`. That is a token or connectivity problem — stop and diagnose; do not run the report as if it were a result.

---

## Phase 6 — Report

```bash
python3 scripts/report.py "$(cat results/LATEST)"
```

Writes `report.md` and prints it. An exit is **OK** only when all of these hold:

- its IP differs from the baseline,
- it is not on the baseline's network,
- the download returned 200/206 with the expected byte count,
- a SHA-256 was computed,
- and the payment (if `payment.json` is present) verified on-chain.

It also compares hashes across exits hitting the same mirror, which catches truncation or corruption that a byte count alone would miss.

**Acceptance:** `report.md` exists, covers every probed exit, includes the on-chain payment section, and states one verdict:

- **PASS** — all exits routed through a different network and passed size + hash.
- **PARTIAL** — some exits passed; the rest are listed.
- **FAIL** — no exit passed. The proxy did not work; say so plainly.

---

## Phase 7 — Hand back

Report in chat:

- package bought, price paid, settlement tx and whether it verified on-chain
- baseline IP, country, AS
- per-exit table (or a pointer to `report.md`): IP, country/edge, latency, Mbps, hash status
- total data consumed vs the package cap
- any anomalies: source disagreement, country mismatch, corruption, retries

Then rotate the token so the one on disk cannot be reused:

```bash
X402SOCKS_TOKEN="$(<tokens/proxy-token)" \
  .opencode/skills/x402socks/scripts/x402socks.sh rotate
```

Save the new token over `tokens/proxy-token` (mode `0600`). Do not print it.

---

## Evidence matrix

| Claim | What proves it | What does **not** |
| --- | --- | --- |
| Paid the vendor | `payment.json`: USDC `Transfer` to the 402 `payTo`, amount matches, tx succeeded | HTTP 200 from the vendor |
| Traffic went through the proxy | exit IP ≠ baseline **and** different AS/org, agreed by three IP sources | curl exited 0 |
| The exit is where advertised | country + Cloudflare edge match the node's region | hostname contains `eu` |
| The download worked | exact expected bytes **and** SHA-256 recorded | bytes > 0 |
| Not a one-off | every usable exit, back to back, same run | one lucky exit |

---

## Manual fallback

If a script misbehaves, take the same measurements by hand.

**Pre-proxy control** (already in `baseline.json`):

```bash
curl -sS --noproxy '*' https://ipinfo.io/json | jq -c '{ip,city,country,org}'
```

**Per exit, three IP sources:**

```bash
(
  TOKEN=$(<"tokens/proxy-token")
  EXITNODE=eu-north1
  PROXY="socks5h://$EXITNODE.x402socks.com:1080"
  for u in https://ipinfo.io/json https://ifconfig.co/json; do
    curl --proxy "$PROXY" --proxy-user "$TOKEN:$TOKEN" -sS --max-time 30 "$u" | jq -c .
  done
  curl --proxy "$PROXY" --proxy-user "$TOKEN:$TOKEN" -sS --max-time 30 \
    https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|loc|colo)='
)
```

**Throughput + integrity** (100 MB, hashed):

```bash
TOKEN=$(<"tokens/proxy-token")
curl --proxy "socks5h://eu-north1.x402socks.com:1080" --proxy-user "$TOKEN:$TOKEN" \
  -r 0-104857599 -o /tmp/probe.bin -sS \
  -w 'code=%{http_code} bytes=%{size_download} bytes_per_s=%{speed_download}\n' \
  https://lon1-eri.speedtest.network.ovh.net/files/100Mb.dat
ls -l /tmp/probe.bin
shasum -a 256 /tmp/probe.bin
```

`speed_download` is **bytes** per second; × 8 ÷ 1e6 gives Mbps. Compare `bytes` to the file's `Content-Length` and compare the hash across exits using the same mirror.

---

## Stop conditions

Stop and report — do not retry blindly — if:

- the purchase returns `502` (settled but not provisioned: recover, never repay)
- a `402` persists after a correctly signed retry
- `verify-payment.sh` finds no matching transfer
- more than two exits fail
- any command would exceed the package's `max_bytes`
- a key or token is about to be printed
