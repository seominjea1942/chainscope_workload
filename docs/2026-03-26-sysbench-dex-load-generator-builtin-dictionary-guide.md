# How to Modify the Built-in Dictionary for the Sysbench DEX Load Generator

## Purpose

This document explains how to modify the built-in token dictionary used by the Sysbench DEX load generator.

Use this guide when you want to:

- add or remove predefined tokens
- change the initial reference price for a token
- move a token between quote-token and normal-token lists
- adjust the token tier used by the generator

This guide describes the current implementation in this workspace.

## Where the Built-in Dictionary Lives

The built-in dictionary is defined in:

- `sysbench_dex_loadgen/lib/reference.lua`

That file currently contains two main lists:

- `quote_assets`
- `named_assets`

## What Each List Means

### `quote_assets`

Tokens in `quote_assets` are treated as quote-token candidates when pools are generated.

Examples:

- `USDC`
- `USDT`
- `SOL`
- `ETH`
- `WBTC`

These entries strongly influence:

- which quote side appears in pools
- the derived pool price
- the overall market shape

### `named_assets`

Tokens in `named_assets` are treated as predefined non-quote token candidates.

These entries provide the first batch of realistic named tokens before the generator falls back to synthetic expansion.

## Current Entry Format

Each dictionary entry uses this structure:

```lua
{symbol = "RAY", name = "Raydium", tier = "head", price_usd = 2.35}
```

Field meanings:

- `symbol`: token symbol shown in generated token rows
- `name`: token name shown in generated token rows
- `tier`: market tier used by the generator
- `price_usd`: initial reference price seed in USD

## Important Clarification About Price

The `price_usd` field in the built-in dictionary is not a live market price feed.

It is an offline reference price seed used during generation.

The current generator uses it in this way:

1. it loads token reference entries from `reference.lua`
2. it maps `price_usd` into an internal token price seed
3. it derives each pool's initial `price_usd` from the base token price seed and the quote token price seed

So if you change a token's `price_usd` in the dictionary, you are changing the starting price model for generated pools related to that token.

## Supported Tier Values

The current implementation uses three token tiers:

- `head`
- `mid`
- `tail`

At the moment, these tiers influence generation behavior such as:

- relative prominence
- price-seed behavior for synthetic tokens
- pool heat tendency
- token safety scoring

If you introduce a new tier name without updating the generator logic, the result may be inconsistent.

## How to Add a New Token

### Add a new quote token

Add a row to `quote_assets` in `sysbench_dex_loadgen/lib/reference.lua`.

Example:

```lua
{symbol = "FDUSD", name = "First Digital USD", tier = "head", price_usd = 1.0}
```

Use this when the token should appear on the quote side of generated pools.

### Add a new normal token

Add a row to `named_assets`.

Example:

```lua
{symbol = "KMNO", name = "Kamino", tier = "mid", price_usd = 0.84}
```

Use this when the token should behave like a predefined market asset rather than a quote token.

## How to Update an Existing Token

Edit the existing row in `reference.lua`.

You can change:

- `symbol`
- `name`
- `tier`
- `price_usd`

Example:

```lua
{symbol = "BONK", name = "Bonk", tier = "mid", price_usd = 0.000045}
```

Typical reasons to update an entry:

- the initial price seed is too high or too low
- the token should be more prominent or less prominent
- the token name should match the demo story

## How to Remove a Token

Delete the corresponding row from either `quote_assets` or `named_assets`.

Be careful when removing quote assets.

The current generator expects a healthy quote-token set. Removing too many quote tokens will reduce variety and may make pool generation less convincing.

## How to Move a Token Between Quote and Non-Quote Roles

Move the entry between:

- `quote_assets`
- `named_assets`

This is the correct way to change whether the token participates as a quote-token candidate.

Do not keep the same token in both lists unless you intentionally want duplicate semantic roles in the generated catalog.

## What Happens When the Dictionary Is Smaller Than `--token-count`

The built-in dictionary is only the first layer.

If `--token-count` is larger than the total number of predefined entries, the generator creates additional synthetic tokens automatically.

That means:

- the dictionary does not need to contain every generated token
- predefined entries shape the most recognizable part of the dataset
- synthetic entries fill the long tail

## Recommended Editing Rules

- Keep major quote assets in `quote_assets`.
- Keep stablecoins near `price_usd = 1.0`.
- Use `head` for highly recognizable tokens.
- Use `mid` for established but less dominant tokens.
- Use `tail` for niche or speculative tokens.
- Avoid unrealistic price seeds unless the demo intentionally needs them.
- Prefer small, reviewable edits instead of replacing the whole dictionary at once.

## Example Change Set

This example:

- adds `FDUSD` as a quote token
- adds `KMNO` as a named token
- updates the `BONK` reference price

```lua
M.quote_assets = {
  {symbol = "USDC", name = "USD Coin", tier = "head", price_usd = 1.0},
  {symbol = "USDT", name = "Tether USD", tier = "head", price_usd = 1.0},
  {symbol = "FDUSD", name = "First Digital USD", tier = "head", price_usd = 1.0},
}

M.named_assets = {
  {symbol = "BONK", name = "Bonk", tier = "mid", price_usd = 0.000045},
  {symbol = "KMNO", name = "Kamino", tier = "mid", price_usd = 0.84},
}
```

Do not copy this example as a full replacement unless that is really what you want. It only illustrates the shape of the change.

## How to Verify Your Changes

After editing the dictionary, run a fresh seed operation.

Example:

```bash
sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_catalog_seed \
  --profile=tiny \
  run
```

Then inspect the generated rows in MySQL or TiDB.

Useful checks:

```sql
SELECT symbol, name, tier, is_quote
FROM tokens
ORDER BY symbol
LIMIT 20;

SELECT token_base_address, token_quote_address, price_usd
FROM pools
ORDER BY address
LIMIT 20;
```

You should confirm:

- the new tokens appear in `tokens`
- quote tokens are actually used on the quote side of pools
- pool prices still look reasonable
- the resulting dataset still matches the intended demo story

## Current Limitations

The current implementation does not yet model a full business taxonomy for tokens or pools.

Right now, the built-in dictionary mainly controls:

- recognizable token identities
- quote-token candidates
- initial price seeds
- tier hints

If you need richer classification such as:

- meme
- governance
- stable
- bluechip
- concentrated pool
- stable pool
- hot pool

then the generator logic and schema should be extended together rather than only editing `reference.lua`.
