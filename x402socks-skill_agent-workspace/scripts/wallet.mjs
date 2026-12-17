#!/usr/bin/env node
// Setup helper: print the wallet address and its Base USDC balance. Read-only.
// Run before a field test to confirm the wallet is funded.

import { readFileSync, existsSync } from "node:fs";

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

const fail = (message) => {
  console.error(`error: ${message}`);
  process.exit(1);
};

const KEY = (process.env.EVM_PRIVATE_KEY ?? "").trim();
if (!/^0x[0-9a-fA-F]{64}$/.test(KEY)) fail("EVM_PRIVATE_KEY missing or malformed in .env");

const { privateKeyToAccount } = await import("viem/accounts");
const { createPublicClient, http, formatUnits, erc20Abi } = await import("viem");
const { base } = await import("viem/chains");

const USDC_BASE = "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913";

const account = privateKeyToAccount(KEY);
const RPC = (process.env.BASE_RPC_URL ?? "").trim() || "https://base-rpc.publicnode.com";
const client = createPublicClient({ chain: base, transport: http(RPC) });

const [usdc, gas] = await Promise.all([
  client.readContract({
    address: USDC_BASE,
    abi: erc20Abi,
    functionName: "balanceOf",
    args: [account.address],
  }),
  client.getBalance({ address: account.address }),
]);

const usdcHuman = Number(formatUnits(usdc, 6));

console.log(`address: ${account.address}`);
console.log(`USDC:    ${formatUnits(usdc, 6)}`);
console.log(`ETH:     ${formatUnits(gas, 18)} (gas; normally unnecessary — EIP-3009 is relayed)`);

if (usdcHuman < 1) {
  console.error("\nwarning: balance under 1 USDC — the cheapest package costs $1.00");
  process.exit(3);
}
