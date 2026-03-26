CREATE TABLE IF NOT EXISTS tokens (
  address VARCHAR(64) NOT NULL PRIMARY KEY,
  symbol VARCHAR(32) NOT NULL,
  name VARCHAR(128) NOT NULL,
  chain_id BIGINT NOT NULL DEFAULT 1,
  tier VARCHAR(16) NOT NULL,
  is_quote TINYINT(1) NOT NULL DEFAULT 0,
  created_at DATETIME NOT NULL,
  updated_at DATETIME NOT NULL
);

CREATE TABLE IF NOT EXISTS pools (
  address VARCHAR(64) NOT NULL PRIMARY KEY,
  token_base_address VARCHAR(64) NOT NULL,
  token_quote_address VARCHAR(64) NOT NULL,
  price_usd DECIMAL(24, 10) NOT NULL,
  liquidity_usd DECIMAL(24, 2) NOT NULL,
  volume_24h_usd DECIMAL(24, 2) NOT NULL,
  heat_score DECIMAL(10, 4) NOT NULL,
  volatility_score DECIMAL(10, 4) NOT NULL,
  age_hours INT NOT NULL,
  created_at DATETIME NOT NULL,
  updated_at DATETIME NOT NULL,
  INDEX idx_pools_base (token_base_address),
  INDEX idx_pools_quote (token_quote_address)
);

CREATE TABLE IF NOT EXISTS token_safety (
  token_address VARCHAR(64) NOT NULL PRIMARY KEY,
  safety_score DECIMAL(10, 4) NOT NULL,
  holder_count BIGINT NOT NULL,
  risk_level VARCHAR(16) NOT NULL,
  flags_json TEXT NULL,
  updated_at DATETIME NOT NULL
);

CREATE TABLE IF NOT EXISTS price_history (
  id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  pool_address VARCHAR(64) NOT NULL,
  candle_start DATETIME NOT NULL,
  interval_min INT NOT NULL,
  open_price_usd DECIMAL(24, 10) NOT NULL,
  high_price_usd DECIMAL(24, 10) NOT NULL,
  low_price_usd DECIMAL(24, 10) NOT NULL,
  close_price_usd DECIMAL(24, 10) NOT NULL,
  volume_usd DECIMAL(24, 2) NOT NULL,
  created_at DATETIME NOT NULL,
  UNIQUE KEY uq_price_history_pool_time (pool_address, candle_start),
  INDEX idx_price_history_pool (pool_address)
);

CREATE TABLE IF NOT EXISTS swap_transactions (
  tx_id VARCHAR(96) NOT NULL PRIMARY KEY,
  pool_address VARCHAR(64) NOT NULL,
  trader_wallet VARCHAR(64) NOT NULL,
  side VARCHAR(8) NOT NULL,
  amount_in DECIMAL(30, 10) NOT NULL,
  amount_out DECIMAL(30, 10) NOT NULL,
  price_usd DECIMAL(24, 10) NOT NULL,
  usd_value DECIMAL(24, 2) NOT NULL,
  block_time DATETIME NOT NULL,
  created_at DATETIME NOT NULL,
  INDEX idx_swap_pool_time (pool_address, block_time),
  INDEX idx_swap_wallet (trader_wallet)
);

CREATE TABLE IF NOT EXISTS wallet_profiles (
  wallet_address VARCHAR(64) NOT NULL PRIMARY KEY,
  label VARCHAR(32) NOT NULL,
  trade_count BIGINT NOT NULL,
  total_volume_usd DECIMAL(24, 2) NOT NULL,
  realized_pnl_usd DECIMAL(24, 2) NOT NULL,
  last_active_at DATETIME NOT NULL,
  updated_at DATETIME NOT NULL
);

CREATE TABLE IF NOT EXISTS defi_events (
  event_id VARCHAR(96) NOT NULL PRIMARY KEY,
  event_type VARCHAR(32) NOT NULL,
  pool_address VARCHAR(64) NULL,
  wallet_address VARCHAR(64) NULL,
  severity VARCHAR(16) NOT NULL,
  headline VARCHAR(255) NOT NULL,
  usd_value DECIMAL(24, 2) NOT NULL,
  occurred_at DATETIME NOT NULL,
  created_at DATETIME NOT NULL,
  INDEX idx_defi_events_pool_time (pool_address, occurred_at),
  INDEX idx_defi_events_type_time (event_type, occurred_at)
);
