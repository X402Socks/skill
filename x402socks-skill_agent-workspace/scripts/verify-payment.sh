#!/usr/bin/env bash
# Prove the payment on-chain with cast against a public RPC.
# Reads tokens/settlement.json (written by purchase.mjs) for expected asset,
# recipient, and amount. Prints JSON to stdout, a summary to stderr.
#
#   ./scripts/verify-payment.sh                  # uses the recorded settlement
#   ./scripts/verify-payment.sh 0xTXHASH         # verify a specific tx
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [ -f .env ]; then
  set -a
  . ./.env
  set +a
fi

die() { printf 'error: %s\n' "$*" >&2; exit 2; }
note() { printf '%s\n' "$*" >&2; }

command -v cast >/dev/null || die "cast (foundry) is required for on-chain verification"
command -v jq   >/dev/null || die "jq is required"

SETTLE="tokens/settlement.json"
[ -f "$SETTLE" ] || die "missing $SETTLE — run scripts/purchase.mjs first"

TX="${1:-}"
if [ -z "$TX" ]; then
  TX="$(jq -r '.transaction // empty' "$SETTLE")"
fi
[ -n "$TX" ] || die "no transaction hash in $SETTLE — pass one explicitly"
printf '%s' "$TX" | grep -qiE '^0x[0-9a-f]{64}$' || die "not a transaction hash: $TX"

USDC="$(jq -r '.asset // empty' "$SETTLE")"
PAY_TO="$(jq -r '.pay_to // empty' "$SETTLE")"
EXPECTED="$(jq -r '.amount_atomic // empty' "$SETTLE")"
[ -n "$USDC" ] || die "no asset in $SETTLE"
[ -n "$PAY_TO" ] || die "no pay_to in $SETTLE"

# Public RPCs, tried in order. No API keys anywhere.
RPC=""
for candidate in "${BASE_RPC_URL:-}" https://base-rpc.publicnode.com https://mainnet.base.org; do
  [ -n "$candidate" ] || continue
  if [ "$(cast chain-id --rpc-url "$candidate" 2>/dev/null || true)" = "8453" ]; then
    RPC="$candidate"
    break
  fi
done
[ -n "$RPC" ] || die "no reachable Base RPC (tried BASE_RPC_URL, publicnode, mainnet.base.org)"

note "rpc: $RPC"
RAW="$(cast receipt "$TX" --rpc-url "$RPC" --json 2>/dev/null || true)"
[ -n "$RAW" ] || die "could not fetch receipt for $TX"

# cast's JSON shape differs by subcommand/version: unwrap when needed.
UNWRAP='def unwrap: if type=="object" and has("data") then .data else . end;'

# On failure cast emits {success:false, data:null, errors:[...]} instead of a receipt.
if [ "$(printf '%s' "$RAW" | jq -r "$UNWRAP unwrap == null")" = "true" ]; then
  reason="$(printf '%s' "$RAW" | jq -r '[.errors[]?.message] | join("; ")' 2>/dev/null || true)"
  die "no receipt for $TX${reason:+ — $reason}"
fi

STATUS="$(printf '%s' "$RAW" | jq -r "$UNWRAP unwrap | .status // \"0x0\"")"
BLOCK_DEC="$(printf '%s' "$RAW" | jq -r "$UNWRAP unwrap | .blockNumber // \"0x0\"")"
BLOCK="$(cast --to-dec "$BLOCK_DEC" 2>/dev/null || echo 0)"

TOPIC="$(cast keccak 'Transfer(address,address,uint256)')"

TRANSFERS="$(printf '%s' "$RAW" | jq -c --arg usdc "$USDC" --arg topic "$TOPIC" "
  $UNWRAP
  unwrap
  | [ (.logs // [])[]
      | select((.address | ascii_downcase) == (\$usdc | ascii_downcase))
      | select(.topics[0] == \$topic)
      | { from: (\"0x\" + (.topics[1][26:])),
          to:   (\"0x\" + (.topics[2][26:])),
          value_hex: .data } ]
")"

MATCHED="[]"
PAYMENT_FOUND=false
AMOUNT_MATCHES=false

while IFS=$'\t' read -r from to value_hex; do
  [ -n "${from:-}" ] || continue
  amount="$(cast --to-dec "$value_hex" 2>/dev/null || echo 0)"
  is_target=false
  if [ "$(printf '%s' "$to" | tr 'A-Z' 'a-z')" = "$(printf '%s' "$PAY_TO" | tr 'A-Z' 'a-z')" ]; then
    is_target=true
    PAYMENT_FOUND=true
    if [ -z "$EXPECTED" ] || [ "$amount" = "$EXPECTED" ]; then AMOUNT_MATCHES=true; fi
  fi
  MATCHED="$(printf '%s' "$MATCHED" | jq -c --arg from "$from" --arg to "$to" \
    --arg amount "$amount" --argjson target "$is_target" \
    '. + [{from:$from, to:$to, amount_atomic:$amount, to_expected_recipient:$target}]')"
done < <(printf '%s' "$TRANSFERS" | jq -r '.[] | [.from, .to, .value_hex] | @tsv')

OUT="$(jq -n \
  --arg tx "$TX" --arg rpc "$RPC" --arg status "$STATUS" --argjson block "${BLOCK:-0}" \
  --arg asset "$USDC" --arg pay_to "$PAY_TO" --arg expected "$EXPECTED" \
  --argjson transfers "$MATCHED" --argjson found "$PAYMENT_FOUND" \
  --argjson matches "$AMOUNT_MATCHES" '
  {
    tx: $tx, rpc: $rpc,
    status: (if $status == "0x1" then "success" else "failed" end),
    block: $block,
    asset: $asset,
    pay_to: $pay_to,
    expected_amount_atomic: (if $expected == "" then null else $expected end),
    transfers: $transfers,
    payment_found: $found,
    amount_matches: $matches,
    verified: (($status == "0x1") and $found and $matches)
  }')"

printf '%s\n' "$OUT"
note ""
note "tx:       $TX"
note "status:   $(printf '%s' "$OUT" | jq -r '"\(.status)  block \(.block)"')"
printf '%s' "$OUT" | jq -r '
  if .payment_found | not then "transfer: no Transfer to \(.pay_to) found"
  else
    "transfer: \([.transfers[] | select(.to_expected_recipient) | .amount_atomic + " atomic USDC"] | join(", ")) to \(.pay_to)"
    + (if .amount_matches then "" else "  (expected \(.expected_amount_atomic // "?"))" end)
  end' | sed 's/^/          /' >&2

if [ "$(printf '%s' "$OUT" | jq -r '.verified')" = "true" ]; then
  note "verified: payment settled on-chain"
  exit 0
fi

note "NOT verified — check the tx, the recipient, or whether settlement is still pending"
exit 1
