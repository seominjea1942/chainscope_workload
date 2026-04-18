/**
 * ChainScope Database Audit Script
 *
 * Run: npx tsx scripts/audit-db.ts
 *
 * Checks data quality against real Solana DEX patterns.
 * Use this before scaling to 10B or switching production DB.
 */

import mysql from "mysql2/promise";
import dotenv from "dotenv";
dotenv.config({ path: ".env.local" });

async function main() {
const conn = await mysql.createConnection({
  host: process.env.TIDB_HOST,
  port: Number(process.env.TIDB_PORT) || 4000,
  user: process.env.TIDB_USER,
  password: process.env.TIDB_PASSWORD,
  database: process.env.TIDB_DATABASE,
  ssl: { rejectUnauthorized: true },
});

const db = process.env.TIDB_DATABASE;
let issues = 0;
let warnings = 0;

function fail(msg: string) {
  console.log(`  🔴 FAIL: ${msg}`);
  issues++;
}
function warn(msg: string) {
  console.log(`  🟡 WARN: ${msg}`);
  warnings++;
}
function pass(msg: string) {
  console.log(`  ✅ PASS: ${msg}`);
}

// ─────────────────────────────────────────────────
console.log(`\n🔍 ChainScope DB Audit — ${db}\n`);

// ── 1. Table sizes ──────────────────────────────
console.log("═══ 1. TABLE SIZES ═══");
const requiredTables = [
  "pools", "tokens", "swap_transactions", "defi_events",
  "wallet_profiles", "price_history", "pattern_embeddings",
  "pattern_shape_embeddings", "token_safety", "pool_stats_live",
  "performance_metrics",
];
for (const t of requiredTables) {
  try {
    const [r] = await conn.query<any[]>(`SELECT COUNT(*) as c FROM \`${t}\``);
    const count = r[0].c;
    if (count === 0) warn(`${t} is empty (0 rows)`);
    else pass(`${t}: ${count.toLocaleString()} rows`);
  } catch {
    fail(`${t} table does not exist`);
  }
}

// ── 2. DEX casing consistency ───────────────────
console.log("\n═══ 2. DEX CASING ═══");
const [dexes] = await conn.query<any[]>(
  "SELECT dex, COUNT(*) as c FROM pools GROUP BY dex ORDER BY c DESC"
);
const dexLower = new Map<string, string[]>();
for (const d of dexes) {
  const key = (d.dex || "").toLowerCase();
  if (!dexLower.has(key)) dexLower.set(key, []);
  dexLower.get(key)!.push(d.dex);
}
let casingIssue = false;
for (const [key, variants] of dexLower) {
  if (variants.length > 1) {
    fail(`DEX "${key}" has inconsistent casing: ${variants.join(", ")}`);
    casingIssue = true;
  }
}
if (!casingIssue) pass("All DEX names have consistent casing");

// ── 3. Zero/null values in pools ────────────────
console.log("\n═══ 3. POOL DATA QUALITY ═══");
const checks = [
  { col: "price_usd", label: "Zero/null price" },
  { col: "liquidity_usd", label: "Zero/null liquidity" },
  { col: "volume_24h", label: "Zero/null volume_24h" },
];
const [totalPools] = await conn.query<any[]>("SELECT COUNT(*) as c FROM pools");
const poolCount = totalPools[0].c;
for (const check of checks) {
  const [r] = await conn.query<any[]>(
    `SELECT COUNT(*) as c FROM pools WHERE ${check.col} IS NULL OR ${check.col} = 0`
  );
  const pct = ((r[0].c / poolCount) * 100).toFixed(1);
  if (r[0].c > 0) warn(`${check.label}: ${r[0].c} pools (${pct}%)`);
  else pass(`${check.label}: 0`);
}

// ── 4. Price distribution (Solana realism) ──────
console.log("\n═══ 4. PRICE DISTRIBUTION ═══");
console.log("  (Real Solana: ~60% under $0.01, ~25% $0.01-$1, ~10% $1-$20, ~5% $20+)");
const [priceDist] = await conn.query<any[]>(`
  SELECT
    SUM(price_usd > 200) as above_200,
    SUM(price_usd > 20 AND price_usd <= 200) as range_20_200,
    SUM(price_usd > 1 AND price_usd <= 20) as range_1_20,
    SUM(price_usd > 0.01 AND price_usd <= 1) as range_001_1,
    SUM(price_usd > 0 AND price_usd <= 0.01) as range_0_001,
    COUNT(*) as total
  FROM pools WHERE price_usd > 0
`);
const pd = priceDist[0];
const pTotal = Number(pd.total);
const pctAbove200 = (Number(pd.above_200) / pTotal * 100).toFixed(1);
const pct20_200 = (Number(pd.range_20_200) / pTotal * 100).toFixed(1);
const pct1_20 = (Number(pd.range_1_20) / pTotal * 100).toFixed(1);
const pct001_1 = (Number(pd.range_001_1) / pTotal * 100).toFixed(1);
const pct0_001 = (Number(pd.range_0_001) / pTotal * 100).toFixed(1);

console.log(`  $200+:     ${pctAbove200}% (${pd.above_200})`);
console.log(`  $20-200:   ${pct20_200}% (${pd.range_20_200})`);
console.log(`  $1-20:     ${pct1_20}% (${pd.range_1_20})`);
console.log(`  $0.01-1:   ${pct001_1}% (${pd.range_001_1})`);
console.log(`  <$0.01:    ${pct0_001}% (${pd.range_0_001})`);

if (Number(pd.above_200) / pTotal > 0.05) fail("Too many tokens above $200 — unrealistic for Solana");
if (Number(pd.range_0_001) / pTotal < 0.3) warn("Less than 30% of tokens under $0.01 — most Solana tokens are micro-priced");

// ── 5. Value diversity (not uniform/identical) ──
console.log("\n═══ 5. VALUE DIVERSITY ═══");
const diversityChecks = ["price_usd", "volume_24h", "liquidity_usd", "market_cap"];
for (const col of diversityChecks) {
  const [r] = await conn.query<any[]>(`SELECT COUNT(DISTINCT ${col}) as c FROM pools`);
  const distinct = r[0].c;
  const ratio = distinct / poolCount;
  if (ratio < 0.01) fail(`${col}: only ${distinct} distinct values across ${poolCount} pools (${(ratio * 100).toFixed(2)}%) — data looks templated`);
  else if (ratio < 0.1) warn(`${col}: ${distinct} distinct values (${(ratio * 100).toFixed(1)}%) — low diversity`);
  else pass(`${col}: ${distinct} distinct values (${(ratio * 100).toFixed(1)}%)`);
}

// ── 6. Price-volume correlation ─────────────────
console.log("\n═══ 6. PRICE-VOLUME INDEPENDENCE ═══");
const [correlation] = await conn.query<any[]>(`
  SELECT
    (AVG(price_usd * volume_24h) - AVG(price_usd) * AVG(volume_24h)) /
    (STDDEV(price_usd) * STDDEV(volume_24h)) as corr
  FROM pools WHERE price_usd > 0 AND volume_24h > 0
`);
const corr = Number(correlation[0].corr || 0);
console.log(`  Pearson correlation (price vs volume): ${corr.toFixed(3)}`);
if (Math.abs(corr) > 0.7) fail(`Strong correlation (${corr.toFixed(3)}) — price and volume should be more independent on real DEXs`);
else if (Math.abs(corr) > 0.4) warn(`Moderate correlation (${corr.toFixed(3)}) — real DEX data is usually weakly correlated`);
else pass(`Weak correlation (${corr.toFixed(3)}) — realistic`);

// ── 7. Token quality ────────────────────────────
console.log("\n═══ 7. TOKEN QUALITY ═══");

// Symbol length
const [symLen] = await conn.query<any[]>(
  "SELECT AVG(LENGTH(symbol)) as avg_len, MIN(LENGTH(symbol)) as min_len, MAX(LENGTH(symbol)) as max_len FROM tokens"
);
console.log(`  Symbol length: min=${symLen[0].min_len}, avg=${Number(symLen[0].avg_len).toFixed(1)}, max=${symLen[0].max_len}`);
if (Number(symLen[0].avg_len) > 5) fail("Average symbol length > 5 — real crypto symbols are 2-5 chars (SOL, WIF, BONK)");
else pass("Symbol lengths look realistic");

// Embedding coverage
const [embedStats] = await conn.query<any[]>(
  "SELECT COUNT(*) as total, SUM(embedding IS NOT NULL) as with_embed FROM tokens"
);
const embedPct = (Number(embedStats[0].with_embed) / Number(embedStats[0].total) * 100).toFixed(1);
if (Number(embedStats[0].with_embed) < Number(embedStats[0].total)) warn(`Embedding coverage: ${embedPct}% (${embedStats[0].with_embed}/${embedStats[0].total})`);
else pass(`Embedding coverage: 100%`);

// Logo coverage
const [logoStats] = await conn.query<any[]>(
  "SELECT SUM(logo_url IS NULL OR logo_url = '') as no_logo, COUNT(*) as total FROM tokens"
);
if (Number(logoStats[0].no_logo) === Number(logoStats[0].total)) warn("All tokens have NULL logo_url — consider dicebear URLs");
else pass(`Logo coverage: ${(((Number(logoStats[0].total) - Number(logoStats[0].no_logo)) / Number(logoStats[0].total)) * 100).toFixed(0)}%`);

// ── 8. Swap transaction quality ─────────────────
console.log("\n═══ 8. SWAP TRANSACTIONS ═══");
const [swapCount] = await conn.query<any[]>("SELECT COUNT(*) as c FROM swap_transactions");
if (swapCount[0].c === 0) {
  warn("swap_transactions is empty — waiting for data generation");
} else {
  const [zeroBase] = await conn.query<any[]>("SELECT COUNT(*) as c FROM swap_transactions WHERE base_amount = 0");
  if (zeroBase[0].c > 0) warn(`${zeroBase[0].c} rows with base_amount = 0`);
  else pass("No zero base_amount rows");

  const [baseDist] = await conn.query<any[]>(`
    SELECT SUM(base_amount < 0.005) as tiny, COUNT(*) as total FROM swap_transactions WHERE base_amount > 0
  `);
  const tinyPct = (Number(baseDist[0].tiny) / Number(baseDist[0].total) * 100).toFixed(1);
  if (Number(tinyPct) > 30) warn(`${tinyPct}% of base_amounts < 0.005 — too many sub-penny amounts, check token price distribution`);
  else pass(`Sub-0.005 base_amounts: ${tinyPct}%`);
}

// ── 9. Referential integrity ────────────────────
console.log("\n═══ 9. REFERENTIAL INTEGRITY ═══");
const [orphanSwaps] = await conn.query<any[]>(
  "SELECT COUNT(*) as c FROM swap_transactions st LEFT JOIN pools p ON st.pool_address = p.address WHERE p.address IS NULL"
);
if (orphanSwaps[0].c > 0) fail(`${orphanSwaps[0].c} swaps reference non-existent pools`);
else pass("All swaps reference valid pools");

const [orphanPools] = await conn.query<any[]>(
  "SELECT COUNT(*) as c FROM pools p LEFT JOIN tokens t ON p.token_base_address = t.address WHERE t.address IS NULL"
);
if (orphanPools[0].c > 0) fail(`${orphanPools[0].c} pools reference non-existent base tokens`);
else pass("All pools reference valid tokens");

// ── 10. Address format ──────────────────────────
console.log("\n═══ 10. ADDRESS FORMAT ═══");
const [seqTokens] = await conn.query<any[]>("SELECT COUNT(*) as c FROM tokens WHERE address REGEXP '^tok_'");
const [seqWallets] = await conn.query<any[]>("SELECT COUNT(*) as c FROM swap_transactions WHERE trader_wallet REGEXP '^wallet_'");
const [seqPools] = await conn.query<any[]>("SELECT COUNT(*) as c FROM pools WHERE address REGEXP '^pool_'");
if (seqTokens[0].c > 0) fail(`${seqTokens[0].c} tokens with sequential "tok_" addresses`);
if (seqWallets[0].c > 0) fail(`${seqWallets[0].c} wallets with sequential "wallet_" addresses`);
if (seqPools[0].c > 0) fail(`${seqPools[0].c} pools with sequential "pool_" addresses`);
if (seqTokens[0].c === 0 && seqWallets[0].c === 0 && seqPools[0].c === 0) pass("No sequential address patterns");

const [addrLen] = await conn.query<any[]>("SELECT MIN(LENGTH(address)) as min_l, MAX(LENGTH(address)) as max_l FROM tokens");
if (addrLen[0].min_l < 32 || addrLen[0].max_l > 44) warn(`Token address lengths: ${addrLen[0].min_l}-${addrLen[0].max_l} (expected 32-44 for Solana)`);
else pass(`Token address lengths: ${addrLen[0].min_l}-${addrLen[0].max_l}`);

// ── 11. created_at column ───────────────────────
console.log("\n═══ 11. INFRASTRUCTURE ═══");
try {
  const [cols] = await conn.query<any[]>("SHOW COLUMNS FROM swap_transactions LIKE 'created_at'");
  if (cols.length > 0) pass(`created_at exists: ${cols[0].Type}`);
  else fail("created_at column missing on swap_transactions — needed for write throughput measurement");
} catch {
  fail("Cannot check created_at column");
}

// ── 12. pool_stats_live ─────────────────────────
const [statsCount] = await conn.query<any[]>("SELECT COUNT(*) as c FROM pool_stats_live");
if (statsCount[0].c === 0) warn("pool_stats_live is empty — UI will show 0 for makers/txn counts");
else pass(`pool_stats_live: ${statsCount[0].c} rows`);

// ── Summary ─────────────────────────────────────
console.log("\n══════════════════════════════════");
console.log(`  AUDIT COMPLETE: ${issues} issues, ${warnings} warnings`);
if (issues === 0 && warnings === 0) console.log("  🎉 All checks passed!");
else if (issues === 0) console.log("  ⚠️  No blockers, but warnings should be addressed");
else console.log("  ❌ Issues found — fix before scaling/production");
console.log("══════════════════════════════════\n");

await conn.end();
}

main().catch(console.error);
