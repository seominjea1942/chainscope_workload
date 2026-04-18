-- Chainscope schema v2 — matches live TiDB Cloud Starter cluster.
-- If upgrading from an older workload schema, DROP all tables first.

CREATE TABLE IF NOT EXISTS tokens (
  `address` varchar(64) NOT NULL,
  `name` varchar(128) DEFAULT NULL,
  `symbol` varchar(32) DEFAULT NULL,
  `decimals` int DEFAULT 9,
  `logo_url` varchar(512) DEFAULT NULL,
  `coingecko_id` varchar(128) DEFAULT NULL,
  `created_at` timestamp DEFAULT CURRENT_TIMESTAMP,
  `embedding` vector(1536) DEFAULT NULL,
  `search_popularity` int unsigned DEFAULT 0,
  `category` varchar(50) DEFAULT NULL,
  PRIMARY KEY (`address`),
  KEY `idx_symbol` (`symbol`),
  FULLTEXT INDEX `idx_tokens_fts`(`name`) WITH PARSER STANDARD,
  VECTOR INDEX `idx_tokens_embedding`((VEC_COSINE_DISTANCE(`embedding`)))
);

CREATE TABLE IF NOT EXISTS pools (
  `address` varchar(64) NOT NULL,
  `dex` varchar(32) DEFAULT NULL,
  `token_base_symbol` varchar(32) DEFAULT NULL,
  `token_base_address` varchar(64) DEFAULT NULL,
  `token_quote_symbol` varchar(32) DEFAULT NULL,
  `token_quote_address` varchar(64) DEFAULT NULL,
  `price_usd` double DEFAULT NULL,
  `price_change_5m` double DEFAULT NULL,
  `price_change_1h` double DEFAULT NULL,
  `price_change_6h` double DEFAULT NULL,
  `price_change_24h` double DEFAULT NULL,
  `volume_5m` double DEFAULT NULL,
  `volume_1h` double DEFAULT NULL,
  `volume_6h` double DEFAULT NULL,
  `volume_24h` double DEFAULT NULL,
  `liquidity_usd` double DEFAULT NULL,
  `market_cap` double DEFAULT NULL,
  `fdv` double DEFAULT NULL,
  `txns_5m_buys` int DEFAULT 0,
  `txns_5m_sells` int DEFAULT 0,
  `txns_1h_buys` int DEFAULT 0,
  `txns_1h_sells` int DEFAULT 0,
  `txns_24h_buys` int DEFAULT 0,
  `txns_24h_sells` int DEFAULT 0,
  `pool_created_at` timestamp NULL DEFAULT NULL,
  `last_updated` timestamp DEFAULT CURRENT_TIMESTAMP,
  `pool_type` varchar(20) DEFAULT 'AMM',
  PRIMARY KEY (`address`),
  KEY `idx_volume` (`volume_24h`),
  KEY `idx_liquidity` (`liquidity_usd`),
  KEY `idx_base_token` (`token_base_address`),
  KEY `idx_quote_token` (`token_quote_address`),
  KEY `idx_dex` (`dex`),
  KEY `idx_price_change_24h` (`price_change_24h`),
  KEY `idx_screener_composite` (`volume_24h`, `liquidity_usd`, `pool_created_at`),
  FULLTEXT INDEX `idx_pools_fts`(`token_base_symbol`) WITH PARSER STANDARD
);

CREATE TABLE IF NOT EXISTS swap_transactions (
  `id` bigint NOT NULL AUTO_RANDOM(5),
  `generation_key` varchar(191) DEFAULT NULL,
  `signature` varchar(128) DEFAULT NULL,
  `timestamp` bigint DEFAULT NULL,
  `created_at` timestamp(3) DEFAULT CURRENT_TIMESTAMP(3),
  `pool_address` varchar(64) DEFAULT NULL,
  `dex` varchar(32) DEFAULT NULL,
  `side` enum('buy','sell') DEFAULT NULL,
  `base_amount` double DEFAULT NULL,
  `quote_amount` double DEFAULT NULL,
  `usd_value` double DEFAULT NULL,
  `trader_wallet` varchar(64) DEFAULT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_generation_key` (`generation_key`),
  KEY `idx_created_at` (`created_at`),
  KEY `idx_pool_time` (`pool_address`, `timestamp`),
  KEY `idx_trader` (`trader_wallet`),
  KEY `idx_timestamp` (`timestamp`),
  UNIQUE KEY `signature` (`signature`)
);

CREATE TABLE IF NOT EXISTS defi_events (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `event_type` enum('swap','whale','large_trade','smart_money','liquidity_add','liquidity_remove','new_pool') DEFAULT NULL,
  `severity` varchar(16) DEFAULT NULL,
  `description` text DEFAULT NULL,
  `timestamp` bigint DEFAULT NULL,
  `pool_address` varchar(64) DEFAULT NULL,
  `dex` varchar(32) DEFAULT NULL,
  `trader_wallet` varchar(64) DEFAULT NULL,
  `usd_value` double DEFAULT NULL,
  `created_at` timestamp DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_type_time` (`event_type`, `created_at`),
  KEY `idx_pool` (`pool_address`),
  KEY `idx_timestamp` (`timestamp`),
  FULLTEXT INDEX `idx_events_desc_ft`(`description`) WITH PARSER STANDARD,
  KEY `idx_events_pool_ts` (`pool_address`, `timestamp`)
);

CREATE TABLE IF NOT EXISTS token_safety (
  `token_address` varchar(64) NOT NULL,
  `holder_count` int DEFAULT 0,
  `is_mintable` tinyint(1) DEFAULT 0,
  `is_freezable` tinyint(1) DEFAULT 0,
  `top10_holder_pct` double DEFAULT NULL,
  `updated_at` timestamp DEFAULT CURRENT_TIMESTAMP,
  `is_verified` tinyint(1) DEFAULT 0,
  `is_lp_burned` tinyint(1) DEFAULT 0,
  `lp_locked` tinyint(1) DEFAULT 0,
  `risk_score` int DEFAULT NULL,
  PRIMARY KEY (`token_address`)
);

CREATE TABLE IF NOT EXISTS wallet_profiles (
  `address` varchar(64) NOT NULL,
  `label` enum('whale','smart_money','active_trader','bot','retail') DEFAULT NULL,
  `total_volume` decimal(20,2) DEFAULT NULL,
  `trade_count` int DEFAULT NULL,
  `buy_count` int DEFAULT NULL,
  `sell_count` int DEFAULT NULL,
  `pools_traded` int DEFAULT NULL,
  `avg_trade_size` decimal(16,2) DEFAULT NULL,
  `first_seen` bigint DEFAULT NULL,
  `last_seen` bigint DEFAULT NULL,
  PRIMARY KEY (`address`),
  KEY `idx_label` (`label`),
  KEY `idx_volume` (`total_volume`)
);

CREATE TABLE IF NOT EXISTS prepare_wallet_profile_stage (
  `address` varchar(64) NOT NULL,
  `total_volume` decimal(20,2) DEFAULT NULL,
  `trade_count` bigint DEFAULT NULL,
  `buy_count` bigint DEFAULT NULL,
  `sell_count` bigint DEFAULT NULL,
  `pools_traded` int DEFAULT NULL,
  `avg_trade_size` decimal(16,2) DEFAULT NULL,
  `first_seen` bigint DEFAULT NULL,
  `last_seen` bigint DEFAULT NULL,
  PRIMARY KEY (`address`),
  KEY `idx_volume` (`total_volume`),
  KEY `idx_trade_count` (`trade_count`)
);

CREATE TABLE IF NOT EXISTS prepare_wallet_profile_bucket_checkpoints (
  `run_id` varchar(64) NOT NULL,
  `prefix` varchar(8) NOT NULL,
  `status` varchar(16) NOT NULL,
  `updated_at` timestamp DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`run_id`, `prefix`)
);

CREATE TABLE IF NOT EXISTS pool_stats_live (
  `pool_address` varchar(64) NOT NULL,
  `txn_count_24h` int DEFAULT 0,
  `unique_traders_24h` int DEFAULT 0,
  `buy_count_24h` int DEFAULT 0,
  `sell_count_24h` int DEFAULT 0,
  `buy_sell_ratio` decimal(10,4) DEFAULT 1.0,
  `updated_at` timestamp DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`pool_address`)
);

CREATE TABLE IF NOT EXISTS price_history (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `generation_key` varchar(191) DEFAULT NULL,
  `pool_address` varchar(64) NOT NULL,
  `timestamp` bigint NOT NULL,
  `open` decimal(20,10) DEFAULT NULL,
  `high` decimal(20,10) DEFAULT NULL,
  `low` decimal(20,10) DEFAULT NULL,
  `close` decimal(20,10) DEFAULT NULL,
  `volume` decimal(16,2) DEFAULT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_generation_key` (`generation_key`),
  KEY `idx_pool_ts` (`pool_address`, `timestamp`)
);

CREATE TABLE IF NOT EXISTS pattern_embeddings (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `pool_address` varchar(64) NOT NULL,
  `token_base_address` varchar(64) NOT NULL,
  `token_base_symbol` varchar(32) DEFAULT NULL,
  `token_quote_symbol` varchar(32) DEFAULT NULL,
  `pair_name` varchar(64) DEFAULT NULL,
  `dex` varchar(32) NOT NULL,
  `chain` varchar(16) NOT NULL DEFAULT 'solana',
  `embedding` vector(32) NOT NULL COMMENT 'L2-normalized pool metrics vector',
  `volume_24h` decimal(16,2) NOT NULL DEFAULT 0,
  `liquidity_usd` decimal(16,2) NOT NULL DEFAULT 0,
  `market_cap` bigint NOT NULL DEFAULT 0,
  `price_usd` decimal(20,10) NOT NULL DEFAULT 0,
  `price_change_5m` decimal(10,4) DEFAULT 0,
  `price_change_1h` decimal(10,4) DEFAULT 0,
  `price_change_6h` decimal(10,4) DEFAULT 0,
  `price_change_24h` decimal(10,4) DEFAULT 0,
  `embedding_updated_at` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_pool` (`pool_address`),
  KEY `idx_chain` (`chain`),
  KEY `idx_dex` (`dex`),
  KEY `idx_volume` (`volume_24h`),
  KEY `idx_base_token` (`token_base_address`),
  VECTOR INDEX `idx_embedding`((VEC_COSINE_DISTANCE(`embedding`)))
);

CREATE TABLE IF NOT EXISTS pattern_shape_embeddings (
  `pool_address` varchar(64) NOT NULL,
  `token_base_symbol` varchar(32) DEFAULT NULL,
  `token_quote_symbol` varchar(32) DEFAULT NULL,
  `pair_name` varchar(64) DEFAULT NULL,
  `dex` varchar(32) NOT NULL,
  `embedding` vector(32) NOT NULL COMMENT 'Z-normalized PAA price shape vector',
  `volume_24h` decimal(16,2) NOT NULL DEFAULT 0,
  `liquidity_usd` decimal(16,2) NOT NULL DEFAULT 0,
  `price_usd` decimal(20,10) NOT NULL DEFAULT 0,
  `price_change_24h` decimal(10,4) DEFAULT 0,
  `ohlcv_source` varchar(32) DEFAULT 'geckoterminal',
  `candle_count` int DEFAULT 0,
  `updated_at` timestamp DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`pool_address`),
  KEY `idx_volume` (`volume_24h`),
  KEY `idx_dex` (`dex`),
  VECTOR INDEX `idx_shape_embedding`((VEC_COSINE_DISTANCE(`embedding`)))
);

CREATE TABLE IF NOT EXISTS performance_metrics (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `metric_type` varchar(32) DEFAULT NULL,
  `value` double DEFAULT NULL,
  `recorded_at` timestamp DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_type_time` (`metric_type`, `recorded_at`)
);

CREATE TABLE IF NOT EXISTS pool_snapshots (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `pool_address` varchar(64) DEFAULT NULL,
  `snapshot_time` timestamp NULL DEFAULT NULL,
  `price_usd` decimal(20,10) DEFAULT NULL,
  `volume_5m` decimal(16,2) DEFAULT NULL,
  `volume_1h` decimal(16,2) DEFAULT NULL,
  `volume_24h` decimal(16,2) DEFAULT NULL,
  `liquidity_usd` decimal(16,2) DEFAULT NULL,
  `txns_5m` int DEFAULT NULL,
  `txns_1h` int DEFAULT NULL,
  PRIMARY KEY (`id`),
  KEY `idx_pool_time` (`pool_address`, `snapshot_time`),
  KEY `idx_time` (`snapshot_time`)
);

CREATE TABLE IF NOT EXISTS event_templates (
  `id` bigint NOT NULL AUTO_INCREMENT,
  `event_type` varchar(32) DEFAULT NULL,
  `token_symbol` varchar(20) DEFAULT NULL,
  `token_logo_url` varchar(500) DEFAULT NULL,
  `description_template` varchar(500) DEFAULT NULL,
  `wallet_address` varchar(64) DEFAULT NULL,
  `amount_usd` decimal(20,2) DEFAULT NULL,
  `dex_name` varchar(50) DEFAULT NULL,
  `tx_hash` varchar(128) DEFAULT NULL,
  `collected_at` timestamp DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`)
);

CREATE TABLE IF NOT EXISTS api_cache (
  `cache_key` varchar(255) NOT NULL,
  `value` json NOT NULL,
  `expires_at` bigint NOT NULL,
  `updated_at` timestamp DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`cache_key`),
  KEY `idx_expires` (`expires_at`)
);

CREATE TABLE IF NOT EXISTS prepare_runs (
  `run_id` varchar(64) NOT NULL,
  `phase` varchar(32) NOT NULL,
  `profile` varchar(32) NOT NULL,
  `shard_count` int NOT NULL,
  `config_json` json NOT NULL,
  `created_at` timestamp DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`run_id`)
);

CREATE TABLE IF NOT EXISTS prepare_shard_progress (
  `run_id` varchar(64) NOT NULL,
  `shard_id` int NOT NULL,
  `phase` varchar(32) NOT NULL,
  `status` varchar(16) NOT NULL,
  `updated_at` timestamp DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`run_id`, `shard_id`, `phase`)
);

CREATE TABLE IF NOT EXISTS prepare_shard_checkpoints (
  `run_id` varchar(64) NOT NULL,
  `shard_id` int NOT NULL,
  `phase` varchar(32) NOT NULL,
  `stage` varchar(32) NOT NULL,
  `next_swap_index` bigint NOT NULL DEFAULT 1,
  `rng_state` bigint NOT NULL DEFAULT 0,
  `updated_at` timestamp DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`run_id`, `shard_id`, `phase`, `stage`)
);

CREATE TABLE IF NOT EXISTS prepare_append_shard_leases (
  `run_id` varchar(64) NOT NULL,
  `shard_id` int NOT NULL,
  `owner_id` varchar(191) NOT NULL,
  `lease_token` varchar(191) NOT NULL,
  `lease_expires_at` timestamp NOT NULL,
  `heartbeat_at` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `created_at` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updated_at` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`run_id`, `shard_id`),
  KEY `idx_owner` (`owner_id`)
);

CREATE TABLE IF NOT EXISTS prepare_append_swap_batches (
  `run_id` varchar(64) NOT NULL,
  `shard_id` int NOT NULL,
  `batch_start_seq` bigint NOT NULL,
  `batch_end_seq` bigint NOT NULL,
  `start_rng_state` bigint NOT NULL DEFAULT 0,
  `next_rng_state` bigint DEFAULT NULL,
  `status` varchar(16) NOT NULL,
  `owner_id` varchar(191) DEFAULT NULL,
  `lease_token` varchar(191) DEFAULT NULL,
  `attempt` int NOT NULL DEFAULT 1,
  `commit_mode` varchar(16) DEFAULT NULL,
  `last_error` text DEFAULT NULL,
  `claimed_at` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `committed_at` timestamp NULL DEFAULT NULL,
  `updated_at` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`run_id`, `shard_id`, `batch_start_seq`),
  KEY `idx_status` (`run_id`, `shard_id`, `status`, `batch_start_seq`)
);

CREATE TABLE IF NOT EXISTS prepare_materialize_checkpoints (
  `run_id` varchar(64) NOT NULL,
  `stage` varchar(32) NOT NULL,
  `status` varchar(16) NOT NULL,
  `updated_at` timestamp DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`run_id`, `stage`)
);
