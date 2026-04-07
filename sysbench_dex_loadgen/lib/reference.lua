local M = {}

M.quote_assets = {
  {symbol = "USDC", name = "USD Coin", tier = "head", price_usd = 1.0},
  {symbol = "USDT", name = "Tether USD", tier = "head", price_usd = 1.0},
  {symbol = "SOL", name = "Solana", tier = "head", price_usd = 182.0},
  {symbol = "ETH", name = "Ether", tier = "head", price_usd = 3640.0},
  {symbol = "WBTC", name = "Wrapped Bitcoin", tier = "head", price_usd = 67250.0},
}

M.named_assets = {
  {symbol = "RAY", name = "Raydium", tier = "head", price_usd = 2.35},
  {symbol = "JUP", name = "Jupiter", tier = "head", price_usd = 1.42},
  {symbol = "BONK", name = "Bonk", tier = "mid", price_usd = 0.000032},
  {symbol = "PYTH", name = "Pyth Network", tier = "mid", price_usd = 0.72},
  {symbol = "ORCA", name = "Orca", tier = "mid", price_usd = 3.18},
  {symbol = "DRIFT", name = "Drift", tier = "mid", price_usd = 0.94},
  {symbol = "WIF", name = "dogwifhat", tier = "mid", price_usd = 2.27},
  {symbol = "SAMO", name = "Samoyedcoin", tier = "mid", price_usd = 0.018},
  {symbol = "MEW", name = "cat in a dogs world", tier = "tail", price_usd = 0.0065},
  {symbol = "CLOUD", name = "Cloud Protocol", tier = "tail", price_usd = 0.084},
  {symbol = "HONEY", name = "Honey Finance", tier = "tail", price_usd = 0.41},
  {symbol = "METEORA", name = "Meteora", tier = "mid", price_usd = 1.21},
}

M.synthetic_prefixes = {
  "Nova", "Flux", "Orbit", "Vertex", "Nimbus", "Prism", "Pulse", "Drift",
  "Helio", "Astra", "Quartz", "Cinder", "Lumen", "Tidal", "Cobalt", "Ripple",
}

M.synthetic_suffixes = {
  "Fi", "Swap", "Labs", "Chain", "Mint", "DAO", "DEX", "Point",
  "Wave", "Grid", "Scope", "Link", "Forge", "Mesh", "Flow", "Core",
}

M.dex_names = {
  "Raydium", "Meteora", "Orca", "pumpfun", "pumpswap",
}

M.generation_tiers = {
  "hot", "warm", "cold",
}

return M
