#!/usr/bin/env node
// Phase 3: buy an x402socks package and write the token to a 0600 file.
//
// Two modes:
//   node scripts/purchase.mjs                       -> fetch the live 402 quote, spend nothing
//   CONFIRM_PURCHASE=yes node scripts/purchase.mjs  -> sign, pay, provision
//
// The private key is never printed. The token is never printed.

import { mkdirSync, writeFileSync, chmodSync, readFileSync, existsSync } from "node:fs";
import { dirname } from "node:path";

// Node does not read .env; load it without overriding real environment variables.
function loadEnv(path = ".env") {
  if (!existsSync(path)) return;
  for (const raw of readFileSync(path, "utf8").split("\n")) {
    const line = raw.trim();
    if (!line || line.startsWith("#")) continue;
    const eq = line.indexOf("=");
    if (eq === -1) continue;
    const key = line.slice(0, eq).trim();
    let value = line.slice(eq + 1).trim();
    if (
      (value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))
    ) {
      value = value.slice(1, -1);
    }
    if (process.env[key] === undefined) process.env[key] = value;
  }
}

loadEnv();

const PAY = process.env.X402SOCKS_PAY ?? "https://payments.x402socks.com";
const PKG = (process.env.TEST_PACKAGE_ID ?? "").trim();
const KEY = (process.env.EVM_PRIVATE_KEY ?? "").trim();
const MAX_USDC = Number(process.env.MAX_USDC ?? "5");
const CONFIRM = (process.env.CONFIRM_PURCHASE ?? "no").toLowerCase() === "yes";
const TOKEN_FILE = process.env.TOKEN_FILE ?? "tokens/proxy-token";

const fail = (message) => {
  console.error(`error: ${message}`);
  process.exit(1);
};

async function main() {
  if (!PKG) fail("TEST_PACKAGE_ID is not set — copy .env.example to .env and fill it in");
  if (!/^0x[0-9a-fA-F]{64}$/.test(KEY)) fail("EVM_PRIVATE_KEY missing or malformed");

  const url = `${PAY}/v1/access/${encodeURIComponent(PKG)}`;
  const challenge = await fetch(url, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: "{}",
  });

  if (challenge.status === 404) fail(`package not found: ${PKG}`);
  if (challenge.status !== 402) {
    const text = (await challenge.text()).slice(0, 300);
    fail(`expected HTTP 402, got ${challenge.status}: ${text}`);
  }

  const header = challenge.headers.get("payment-required");
  if (!header) fail("402 response carried no PAYMENT-REQUIRED header");

  const decoded = JSON.parse(Buffer.from(header, "base64").toString("utf8"));
  const options = (decoded.accepts ?? []).filter((a) => a.network === "eip155:8453");
  if (options.length === 0) fail("challenge offers no eip155:8453 (Base) payment option");

  const opt = options[0];
  const usd = Number(opt.amount) / 1e6;

  console.log("quote");
  console.log(`  package:  ${PKG}`);
  console.log(`  price:    $${usd.toFixed(2)}  (${opt.amount} atomic USDC)`);
  console.log(`  network:  ${opt.network}`);
  console.log(`  asset:    ${opt.asset}`);
  console.log(`  payTo:    ${opt.payTo}`);
  console.log(`  timeout:  ${opt.maxTimeoutSeconds}s`);

  if (!Number.isFinite(usd)) fail("could not parse amount from challenge");
  if (usd > MAX_USDC) fail(`price $${usd.toFixed(2)} exceeds MAX_USDC=$${MAX_USDC}`);

  if (!CONFIRM) {
    console.error("\nrefusing to spend: set CONFIRM_PURCHASE=yes after human approval");
    process.exit(3);
  }

  const { wrapFetchWithPaymentFromConfig } = await import("@x402/fetch");
  const { ExactEvmScheme } = await import("@x402/evm");
  const { privateKeyToAccount } = await import("viem/accounts");

  const account = privateKeyToAccount(KEY);
  const paidFetch = wrapFetchWithPaymentFromConfig(fetch, {
    schemes: [{ network: "eip155:8453", client: new ExactEvmScheme(account) }],
  });

  const res = await paidFetch(url, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: "{}",
  });

  const text = await res.text();
  if (!res.ok) fail(`purchase failed: HTTP ${res.status} ${text.slice(0, 300)}`);

  let body;
  try {
    body = JSON.parse(text);
  } catch {
    fail("success response was not JSON");
  }

  const token = body.token ?? body?.account?.token;
  if (!token) fail("no token in the success response");

  mkdirSync(dirname(TOKEN_FILE), { recursive: true });
  writeFileSync(TOKEN_FILE, token, { mode: 0o600 });
  chmodSync(TOKEN_FILE, 0o600);

  const account_info = { ...(body.account ?? {}) };
  delete account_info.token;

  const settlement = res.headers.get("payment-response");
  let transaction = null;
  let meta = null;
  if (settlement) {
    try {
      meta = JSON.parse(Buffer.from(settlement, "base64").toString("utf8"));
      transaction = meta.transaction ?? meta.txHash ?? meta.tx_hash ?? null;
    } catch {
      /* header present but not decodable; verify-payment will say so */
    }
  }

  // Evidence trail: what was bought, from whom, for how much, settled by which tx.
  const record = {
    package: PKG,
    price_usd: usd,
    amount_atomic: opt.amount,
    network: opt.network,
    asset: opt.asset,
    pay_to: opt.payTo,
    transaction,
    payment_response: meta,
    account_id: account_info.id ?? account_info.account_id ?? null,
    purchased_at: new Date().toISOString(),
  };
  const settlementFile = `${dirname(TOKEN_FILE)}/settlement.json`;
  writeFileSync(settlementFile, JSON.stringify(record, null, 2), { mode: 0o600 });
  if (transaction) writeFileSync(`${dirname(TOKEN_FILE)}/settlement-tx`, `${transaction}\n`);

  console.log("\nprovisioned");
  console.log(`  account: ${account_info.id ?? account_info.account_id ?? "(see below)"}`);
  console.log(`  token:   written to ${TOKEN_FILE} (mode 0600, not printed)`);
  console.log(`  settle:  ${transaction ?? "no tx in PAYMENT-RESPONSE"}`);
  console.log(`  record:  ${settlementFile}`);
  if (!transaction) {
    console.warn(
      "\nwarning: no settlement tx in the PAYMENT-RESPONSE header. " +
        "verify-payment.sh cannot check the payment without one — inspect " +
        `${settlementFile} (payment_response) or the vendor dashboard before trusting the purchase.`
    );
  }

  if (Object.keys(account_info).length > 0) {
    console.log("\naccount");
    console.log(JSON.stringify(account_info, null, 2));
  }
}

main().catch((err) => fail(err?.message ?? String(err)));
