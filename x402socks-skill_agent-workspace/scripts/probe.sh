#!/usr/bin/env bash
# Phase 4: probe every usable exit.
#
# Per exit it records, through the proxy:
#   - the egress IP from three independent sources (ipinfo, ifconfig.co, Cloudflare)
#   - country / city / ASN / Cloudflare edge as geolocation corroboration
#   - TCP connect + TTFB latency to the regional mirror
#   - a ranged download with expected byte count and SHA-256 integrity
#
# The token is read from a file and passed straight to curl; it is never printed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [ -f .env ]; then
  set -a
  . ./.env
  set +a
fi

die()  { printf 'error: %s\n' "$*" >&2; exit 2; }
note() { printf '%s\n' "$*" >&2; }

OUT="${1:-}"
if [ -z "$OUT" ]; then OUT="$(cat results/LATEST 2>/dev/null || true)"; fi
[ -n "$OUT" ] && [ -d "$OUT" ] || die "no run directory — run scripts/preflight.sh first"

TOKEN_FILE="${TOKEN_FILE:-tokens/proxy-token}"
[ -r "$TOKEN_FILE" ] || die "missing $TOKEN_FILE — buy a package first (PLAN.md phase 3)"
TOKEN="$(tr -d '\r\n' < "$TOKEN_FILE")"
[ -n "$TOKEN" ] || die "$TOKEN_FILE is empty"

SPEED_MB="${SPEED_MB:-100}"
SPEED_TIMEOUT="${SPEED_TIMEOUT:-120}"
RANGE_BYTES=$(( SPEED_MB * 1024 * 1024 ))

head_size() {
  curl -sSI --max-time 15 "https://$1.speedtest.network.ovh.net/files/100Mb.dat" \
    | tr -d '\r' \
    | awk -F': ' 'tolower($1)=="content-length"{print $2; exit}' || true
}

FULL_LON="$(head_size lon1-eri)"; FULL_LON="${FULL_LON:-0}"
FULL_SGP="$(head_size sin1-sgp)"; FULL_SGP="${FULL_SGP:-0}"
FULL_YMQ="$(head_size ymq1-bhs)"; FULL_YMQ="${FULL_YMQ:-0}"

NODES_JSON="$(curl -sS --max-time 20 https://x402socks.com/nodes.json)" || die "could not fetch /nodes.json"
IDS="${EXITS:-$(printf '%s' "$NODES_JSON" | jq -r '.nodes[] | select(.disabled==false and .health=="healthy") | .id')}"
[ -n "$IDS" ] || { printf '%s\n' "$NODES_JSON" | jq -r '.nodes[] | "\(.id) disabled=\(.disabled) health=\(.health)"' >&2; die "no usable exits"; }

JSONL="$OUT/probes.jsonl"
: > "$JSONL"

printf 'probing %s MB per exit across %s exits\n' "$SPEED_MB" "$(printf '%s\n' $IDS | wc -l | tr -d ' ')" >&2
printf '%-14s %-16s %-4s %-5s %8s %10s\n' EXIT IP CC COLO SPEED HASH >&2

trace_field() { printf '%s\n' "$1" | awk -F= -v k="$2" '$1==k{print $2; exit}'; }

for id in $IDS; do
  host="${id}.x402socks.com"

  case "$id" in
    eu-*)   mirror="lon1-eri"; full="$FULL_LON" ;;
    asia-*) mirror="sin1-sgp"; full="$FULL_SGP" ;;
    us-*)   mirror="ymq1-bhs"; full="$FULL_YMQ" ;;
    *)      mirror="lon1-eri"; full="$FULL_LON" ;;
  esac

  case "$id" in
    us-central1|us-east1|us-west1|us-north1) expect="US" ;;
    eu-central1)                            expect="FR" ;;
    eu-north1)                              expect="LV" ;;
    asia-central1)                          expect="HK" ;;
    asia-central2)                          expect="SG" ;;
    asia-west1)                             expect="IN" ;;
    *)                                      expect="?"  ;;
  esac

  region="$(printf '%s' "$NODES_JSON" | jq -r --arg id "$id" '.nodes[] | select(.id==$id) | .label')"
  url="https://${mirror}.speedtest.network.ovh.net/files/100Mb.dat"
  proxy="socks5h://${host}:1080"

  expected="$RANGE_BYTES"
  if [ "$full" -gt 0 ] && [ "$expected" -gt "$full" ]; then expected="$full"; fi

  geo1="$(curl -sS --max-time 30 --proxy "$proxy" --proxy-user "$TOKEN:$TOKEN" \
          https://ipinfo.io/json 2>/dev/null || true)"
  geo2="$(curl -sS --max-time 30 --proxy "$proxy" --proxy-user "$TOKEN:$TOKEN" \
          https://ifconfig.co/json 2>/dev/null || true)"
  trace="$(curl -sS --max-time 30 --proxy "$proxy" --proxy-user "$TOKEN:$TOKEN" \
           https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"

  cf_ip="$(trace_field "$trace" ip)"
  cf_loc="$(trace_field "$trace" loc)"
  cf_colo="$(trace_field "$trace" colo)"

  timing="$(curl -sS -o /dev/null --max-time 30 --proxy "$proxy" --proxy-user "$TOKEN:$TOKEN" \
            -r 0-0 -w '%{time_connect} %{time_starttransfer} %{time_total}' "$url" 2>/dev/null || true)"

  tmp="$(mktemp -t x402probe)"
  speed="$(curl -sS -o "$tmp" --max-time "$SPEED_TIMEOUT" --proxy "$proxy" --proxy-user "$TOKEN:$TOKEN" \
           -r "0-$((expected - 1))" -w '%{http_code} %{size_download} %{speed_download} %{time_total}' \
           "$url" 2>/dev/null || true)"

  sha=""
  if [ -s "$tmp" ]; then
    if command -v shasum >/dev/null 2>&1; then
      sha="$(shasum -a 256 "$tmp" | awk '{print $1}')"
    elif command -v sha256sum >/dev/null 2>&1; then
      sha="$(sha256sum "$tmp" | awk '{print $1}')"
    fi
  fi
  rm -f "$tmp"

  [ -n "$geo1" ]  || geo1='{}'
  [ -n "$geo2" ]  || geo2='{}'
  [ -n "$timing" ] || timing='0 0 0'
  [ -n "$speed" ]  || speed='000 0 0 0'

  line="$(jq -nc \
    --arg exit_id "$id" --arg region "$region" --arg expected_cc "$expect" \
    --arg mirror "$mirror" --arg geo1 "$geo1" --arg geo2 "$geo2" \
    --arg cf_ip "$cf_ip" --arg cf_loc "$cf_loc" --arg cf_colo "$cf_colo" \
    --arg timing "$timing" --arg speed "$speed" --arg sha "$sha" \
    --argjson expected_bytes "$expected" '
      ($geo1 | fromjson? // {}) as $a
    | ($geo2 | fromjson? // {}) as $b
    | ($speed  | split(" ")) as $s
    | ($timing | split(" ")) as $t
    | ([$a.ip, $b.ip, $cf_ip] | map(select(. != null and . != "")) | unique) as $ips
    | ([$a.country, $b.country_iso, $cf_loc] | map(select(. != null and . != "")) | unique) as $ccs
    | {
        exit_id: $exit_id,
        region: $region,
        expected_country: $expected_cc,
        mirror: $mirror,
        proxy_ip: ($a.ip // $b.ip // (if $cf_ip == "" then null else $cf_ip end)),
        country: ($a.country // $b.country_iso // (if $cf_loc == "" then null else $cf_loc end)),
        city: ($a.city // $b.city // null),
        org: ($a.org // $b.asn_org // null),
        cf_edge: (if $cf_colo == "" then null else $cf_colo end),
        sources: {
          ipinfo:   { ip: ($a.ip // null), country: ($a.country // null) },
          ifconfig: { ip: ($b.ip // null), country: ($b.country_iso // null) },
          cloudflare: { ip: (if $cf_ip == "" then null else $cf_ip end),
                        country: (if $cf_loc == "" then null else $cf_loc end),
                        edge: (if $cf_colo == "" then null else $cf_colo end) }
        },
        sources_agree_ip: (($ips | length) == 1),
        sources_agree_country: (($ccs | length) == 1),
        http_code: ($s[0] | tonumber? // 0),
        bytes: ($s[1] | tonumber? // 0),
        expected_bytes: $expected_bytes,
        size_ok: (($s[1] | tonumber? // 0) == $expected_bytes),
        sha256: (if $sha == "" then null else $sha end),
        speed_mbps: ((($s[2] | tonumber? // 0) * 8 / 1000000) * 100 | round / 100),
        request_s: (($s[3] | tonumber? // 0) * 1000 | round / 1000),
        connect_s: (($t[0] | tonumber? // 0) * 1000 | round / 1000),
        ttfb_s: (($t[1] | tonumber? // 0) * 1000 | round / 1000),
        ts: (now | floor)
      }')"

  printf '%s\n' "$line" >> "$JSONL"
  printf '%s\n' "$line" | jq -r '[ .exit_id, (.proxy_ip // "?"), (.country // "?"),
    (.cf_edge // "-"), ((.speed_mbps | tostring) + "M"), ((.sha256 // "none")[0:12]) ] | @tsv' >&2
done

ok_count="$(jq -s '[.[] | select(.proxy_ip != null)] | length' "$JSONL")"
good_count="$(jq -s '[.[] | select(.proxy_ip != null and .size_ok and .sha256 != null)] | length' "$JSONL")"
total_count="$(jq -s 'length' "$JSONL")"

printf '\n%s/%s exits returned an IP, %s/%s also passed size+hash\n' \
  "$ok_count" "$total_count" "$good_count" "$total_count" >&2
printf 'wrote %s\n' "$JSONL" >&2

if [ "$ok_count" -eq 0 ]; then
  note "warning: no exit returned a proxy IP — check the token before trusting the report"
  exit 3
fi
