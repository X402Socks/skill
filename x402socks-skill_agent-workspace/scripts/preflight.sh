#!/usr/bin/env bash
# Phase 1: establish that this machine is NOT proxied before anything is bought.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [ -f .env ]; then
  set -a
  . ./.env
  set +a
fi

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
for t in curl jq; do command -v "$t" >/dev/null || die "$t is required"; done

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="results/$STAMP"
mkdir -p "$OUT"
printf '%s\n' "$OUT" > results/LATEST

printf '== toolchain\n'
curl --version | head -1
jq --version
command -v node >/dev/null && node -v || printf 'MISSING node (needed for purchase.mjs / wallet.mjs)\n'
command -v python3 >/dev/null && python3 -V || printf 'MISSING python3 (needed for report.py)\n'
command -v cast >/dev/null && cast --version | head -1 || printf 'MISSING cast (foundry; needed for verify-payment.sh)\n'

printf '\n== proxy environment (must be empty for a true baseline)\n'
if env | grep -iE '^(http_proxy|https_proxy|all_proxy)=' ; then
  printf 'warning: proxy env vars are set — baseline may not be direct\n' >&2
else
  printf '(none set)\n'
fi

printf '\n== baseline egress (direct)\n'
curl -sS --noproxy '*' --max-time 20 https://ipinfo.io/json > "$OUT/baseline.json" \
  || die "could not reach ipinfo.io directly — check connectivity"
jq -c '{ip,city,region,country,org}' "$OUT/baseline.json"

printf '\n== service\n'
curl -sS --max-time 20 https://x402socks.com/api/health | tee "$OUT/health.json" | jq -c .
curl -sS --max-time 20 https://x402socks.com/nodes.json > "$OUT/nodes.json"
printf 'usable exits: %s\n' "$(jq '[.nodes[] | select(.disabled==false)] | length' "$OUT/nodes.json")"

printf '\n== catalog\n'
curl -sS --max-time 20 https://x402socks.com/catalog.json > "$OUT/catalog.json"
jq -r '.packages[] | "\(.id)\t$\(.price_usd)\t\(.max_bytes/1048576|floor) MB\t\(.name)"' "$OUT/catalog.json"

printf '\nbaseline: %s/baseline.json\n' "$OUT"
printf 'test package id from .env: %s\n' "${TEST_PACKAGE_ID:-<unset>}"
