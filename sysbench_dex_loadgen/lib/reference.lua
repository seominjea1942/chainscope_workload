local M = {}

M.quote_assets = {
  {symbol = "USDC", name = "USD Coin", tier = "head", price_usd = 1.0, address = "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"},
  {symbol = "USDT", name = "Tether USD", tier = "head", price_usd = 1.0, address = "Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB"},
  {symbol = "SOL", name = "Wrapped SOL", tier = "head", price_usd = 182.0, address = "So11111111111111111111111111111111111111112"},
  {symbol = "ETH", name = "Ether (Portal)", tier = "head", price_usd = 3640.0, address = "7vfCXTUXx5WJV5JADk17DUJ4ksgau7utNKj4b963voxs"},
  {symbol = "WBTC", name = "Wrapped BTC (Portal)", tier = "head", price_usd = 67250.0, address = "3NZ9JMVBmGAqocybic2c7LQCJScmgsAZ6vQqTDzcqmJh"},
}

M.named_assets = {
  {symbol = "RAY", name = "Raydium", tier = "head", price_usd = 2.35, address = "4k3Dyjzvzp8eMZWUXbBCjEvwSkkk59S5iCNLY3QrkX6R"},
  {symbol = "JUP", name = "Jupiter", tier = "head", price_usd = 1.42, address = "JUPyiwrYJFskUPiHa7hkeR8VUtAeFoSYbKedZNsDvCN"},
  {symbol = "BONK", name = "Bonk", tier = "mid", price_usd = 0.000032, address = "6dhTynDkYsVM7cbF7TKfC9DWB636TcEM935fq7JzL2ES"},
  {symbol = "PYTH", name = "Pyth Network", tier = "mid", price_usd = 0.72, address = "HZ1JovNiVvGrGNiiYvEozEVgZ58xaU3RKwX8eACQBCt3"},
  {symbol = "ORCA", name = "Orca", tier = "mid", price_usd = 3.18, address = "orcaEKTdK7LKz57vaAYr9QeNsVEPfiu6QeMU1kektZE"},
  {symbol = "SAMO", name = "Samoyed Coin", tier = "mid", price_usd = 0.018, address = "7xKXtg2CW87d97TXJSDpbD5jBkheTqA83TZRuJosgAsU"},
  {symbol = "VANTA", name = "Vanta", tier = "mid", price_usd = 0.94},
  {symbol = "KELP", name = "Kelp", tier = "mid", price_usd = 2.27},
  {symbol = "CIRRUS", name = "Cirrus", tier = "tail", price_usd = 0.0065},
  {symbol = "BRINE", name = "Brine", tier = "tail", price_usd = 0.084},
  {symbol = "AMBER", name = "Amber", tier = "tail", price_usd = 0.41},
  {symbol = "MISTRAL", name = "Mistral", tier = "mid", price_usd = 1.21},
}

M.synthetic_prefixes = {
  "Nova", "Flux", "Orbit", "Vertex", "Nimbus", "Prism", "Pulse", "Drift",
  "Helio", "Astra", "Quartz", "Cinder", "Lumen", "Tidal", "Cobalt", "Ripple",
}

M.synthetic_suffixes = {
  "Fi", "Swap", "Labs", "Chain", "Mint", "DAO", "DEX", "Point",
  "Wave", "Grid", "Scope", "Link", "Forge", "Mesh", "Flow", "Core",
}

M.synthetic_token_identities = {
  {name = "Pulse", symbol = "PULSE", category = "defi"},
  {name = "Drift", symbol = "DRIFT", category = "defi"},
  {name = "Helio", symbol = "HELIO", category = "infrastructure"},
  {name = "Astra", symbol = "ASTRA", category = "gaming"},
  {name = "Nexus", symbol = "NEXUS", category = "infrastructure"},
  {name = "Forge", symbol = "FORGE", category = "gaming"},
  {name = "Prism", symbol = "PRISM", category = "nft"},
  {name = "Mochi", symbol = "MOCHI", category = "meme"},
  {name = "Vector", symbol = "VECTOR", category = "infrastructure"},
  {name = "Canvas", symbol = "CANVAS", category = "nft"},
  {name = "Quest", symbol = "QUEST", category = "gaming"},
  {name = "Rally", symbol = "RALLY", category = "gaming"},
  {name = "Beacon", symbol = "BEACON", category = "infrastructure"},
  {name = "Harbor", symbol = "HARBOR", category = "defi"},
  {name = "Glyph", symbol = "GLYPH", category = "nft"},
  {name = "Wisp", symbol = "WISP", category = "meme"},
  {name = "Summit", symbol = "SUMMIT", category = "defi"},
  {name = "Mosaic", symbol = "MOSAIC", category = "nft"},
  {name = "Orbit", symbol = "ORBIT", category = "infrastructure"},
  {name = "Nova", symbol = "NOVA", category = "meme"},
}

M.synthetic_name_modifiers = {
  "Labs", "Network", "Protocol", "Collective", "Works", "Studio", "Systems", "Prime",
}

M.dex_names = {
  "Raydium", "Meteora", "Orca", "Pumpfun", "Pumpswap",
}

M.generation_tiers = {
  "hot", "warm", "cold",
}

return M
