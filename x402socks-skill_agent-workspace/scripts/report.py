#!/usr/bin/env python3
"""Phase 5: turn baseline.json + probes.jsonl (+ optional payment.json) into a verdict."""

import json
import pathlib
import sys
from collections import defaultdict
from datetime import datetime, timezone


def load_json(path: pathlib.Path):
    try:
        return json.loads(path.read_text())
    except (OSError, json.JSONDecodeError):
        return None


def main() -> None:
    if len(sys.argv) < 2:
        sys.exit("usage: report.py <results/dir>")

    out = pathlib.Path(sys.argv[1])
    base_path = out / "baseline.json"
    probes_path = out / "probes.jsonl"

    if not base_path.exists():
        sys.exit(f"missing {base_path} — run scripts/preflight.sh first")
    if not probes_path.exists():
        sys.exit(f"missing {probes_path} — run scripts/probe.sh first")

    base = json.loads(base_path.read_text())
    probes = [json.loads(line) for line in probes_path.read_text().splitlines() if line.strip()]
    base_ip = base.get("ip")

    payment = load_json(out / "payment.json")
    settlement = load_json(pathlib.Path("tokens/settlement.json"))

    rows = []
    base_org = (base.get("org") or "").strip().lower()
    base_country = (base.get("country") or "").strip().upper()
    for p in probes:
        ip = p.get("proxy_ip")
        code = p.get("http_code")
        num_bytes = p.get("bytes") or 0
        sha = p.get("sha256")
        size_ok = bool(p.get("size_ok"))
        org = (p.get("org") or "").strip()
        cc = (p.get("country") or "").strip().upper()
        routed = bool(ip) and ip != base_ip
        # A CGNAT line can drift between calls, so "different IP" alone is not conclusive.
        # A real exit is hosted on a different network; the same AS + country as the
        # baseline is what a silent direct fallback looks like.
        same_network = bool(
            routed and base_org and org and org.lower() == base_org and cc == base_country
        )
        transferred = code in (200, 206) and num_bytes > 0
        ok = routed and not same_network and transferred and size_ok and bool(sha)
        rows.append(
            {
                "exit": p.get("exit_id", "?"),
                "region": p.get("region", ""),
                "ip": ip,
                "cc": cc or "—",
                "org": org,
                "edge": p.get("cf_edge") or "—",
                "expected_cc": p.get("expected_country") or "?",
                "connect": round((p.get("connect_s") or 0) * 1000, 1),
                "ttfb": round((p.get("ttfb_s") or 0) * 1000, 1),
                "mbps": p.get("speed_mbps", 0),
                "mb": round(num_bytes / 1048576, 2),
                "expected_mb": round((p.get("expected_bytes") or 0) / 1048576, 2),
                "sha": sha,
                "mirror": p.get("mirror", ""),
                "routed": routed,
                "same_network": same_network,
                "size_ok": size_ok,
                "agree_ip": bool(p.get("sources_agree_ip")),
                "agree_cc": bool(p.get("sources_agree_country")),
                "code": code,
                "ok": ok,
            }
        )

    passed = [r for r in rows if r["ok"]]
    if not rows:
        verdict, detail = "FAIL", "No probes recorded."
    elif len(passed) == len(rows):
        verdict, detail = "PASS", f"All {len(rows)} exits: non-baseline IP, full transfer, matching size and hash."
    elif not passed:
        verdict, detail = "FAIL", "No exit met all criteria — see notes below."
    else:
        failed = ", ".join(r["exit"] for r in rows if not r["ok"])
        verdict, detail = "PARTIAL", f"{len(passed)}/{len(rows)} exits passed. Failed: {failed}."

    total_mb = round(sum(r["mb"] for r in rows), 2)
    speeds = [r["mbps"] for r in passed if r["mbps"]]
    avg_mbps = round(sum(speeds) / len(speeds), 2) if speeds else 0.0

    lines = [
        "# x402socks exit-node report",
        "",
        f"- **Run:** `{out.name}`",
        f"- **Generated:** {datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M:%SZ')}",
        f"- **Baseline IP:** `{base_ip}` ({base.get('country', '?')}, {base.get('org', '?')})",
        f"- **Exits probed:** {len(rows)}",
        f"- **Data downloaded:** {total_mb} MB",
        f"- **Average throughput (passing exits):** {avg_mbps} Mbps",
    ]

    if settlement:
        lines.append(
            f"- **Package:** `{settlement.get('package', '?')}` — "
            f"${settlement.get('price_usd', '?')}, {settlement.get('amount_atomic', '?')} atomic USDC"
        )
        lines.append(f"- **Settlement tx:** `{settlement.get('transaction') or 'not recorded'}`")

    lines += [
        "",
        f"## Verdict: {verdict}",
        "",
        detail,
        "",
        "Proof of routing is a proxy IP that differs from the baseline. Proof of transfer is an exact",
        "byte count plus a SHA-256 recorded per exit. Country/edge matching the advertised region is",
        "corroboration only — geolocation databases disagree at the edges.",
        "",
        "## Exits",
        "",
        "| Exit | Region | Proxy IP | CC | Edge | Mbps | MB | SHA-256 | Status |",
        "| --- | --- | --- | --- | --- | ---: | ---: | --- | --- |",
    ]

    for r in rows:
        if r["ok"]:
            status = "OK"
        elif r["same_network"]:
            status = "NOT PROXIED (same AS)"
        elif not r["routed"] and r["ip"]:
            status = "NOT PROXIED"
        elif not r["ip"]:
            status = "NO IP"
        elif r["code"] not in (200, 206):
            status = "HTTP FAIL"
        elif not r["size_ok"]:
            status = "SIZE MISMATCH"
        else:
            status = "NO HASH"
        if r["ok"] and r["cc"] != r["expected_cc"]:
            status = f"OK (CC≠{r['expected_cc']})"
        sha_short = r["sha"][:12] if r["sha"] else "—"
        lines.append(
            f"| `{r['exit']}` | {r['region']} | `{r['ip'] or '—'}` | {r['cc']} | {r['edge']} "
            f"| {r['mbps']} | {r['mb']} | `{sha_short}` | {status} |"
        )

    if payment:
        lines += [
            "",
            "## Payment (on-chain)",
            "",
            f"- **Verified:** {str(payment.get('verified')).lower()}",
            f"- **Status:** {payment.get('status', '?')}",
            f"- **Block:** {payment.get('block', '?')}",
            f"- **Recipient:** `{payment.get('pay_to', '?')}`",
            f"- **Amount matches:** {str(payment.get('amount_matches')).lower()}",
            f"- **RPC:** `{payment.get('rpc', '?')}`",
        ]

    anomalies = []
    for r in rows:
        if not r["ip"]:
            anomalies.append(f"`{r['exit']}` returned no IP — the request failed through the proxy.")
        elif not r["routed"]:
            anomalies.append(f"`{r['exit']}` returned the baseline IP — traffic was not proxied.")
        elif r["same_network"]:
            anomalies.append(
                f"`{r['exit']}` is on the baseline's own ISP/AS (`{r['org']}`) — looks like a direct "
                "fallback even though the IP differs, which a CGNAT line can do by accident."
            )
        if r["ip"] and not r["agree_ip"]:
            anomalies.append(
                f"`{r['exit']}` IP sources disagreed — could be provider anycast, rate limiting, "
                "or (on CGNAT) egress drift. The country/edge columns still corroborate."
            )
        if r["code"] not in (200, 206):
            anomalies.append(f"`{r['exit']}` download returned HTTP {r['code']}.")
        if r["ip"] and not r["size_ok"]:
            anomalies.append(
                f"`{r['exit']}` transferred {r['mb']} MB, expected {r['expected_mb']} MB."
            )
        if r["ip"] and not r["sha"]:
            anomalies.append(f"`{r['exit']}` produced no SHA-256 (empty download?).")
        if r["ok"] and r["cc"] != r["expected_cc"]:
            anomalies.append(
                f"`{r['exit']}` geolocated to {r['cc']}, expected {r['expected_cc']} (not necessarily a fault)."
            )

    # Same mirror, same range, different hash => corruption, not geography.
    by_mirror = defaultdict(set)
    for r in rows:
        if r["sha"]:
            by_mirror[r["mirror"]].add(r["sha"])
    for mirror, hashes in by_mirror.items():
        if len(hashes) > 1:
            anomalies.append(
                f"Mirror `{mirror}` returned {len(hashes)} different hashes across exits — investigate integrity."
            )

    if payment is not None and not payment.get("verified"):
        anomalies.append("Payment did not verify on-chain — treat the token as unproven.")

    if anomalies:
        lines += ["", "## Notes", ""] + [f"- {a}" for a in anomalies]

    report = "\n".join(lines) + "\n"
    (out / "report.md").write_text(report)
    sys.stdout.write(report)
    sys.stdout.write(f"\nwritten: {out / 'report.md'}\n")


if __name__ == "__main__":
    main()
