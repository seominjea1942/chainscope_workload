"""Normalization and distillation helpers for snapshot_builder."""

from __future__ import annotations

import hashlib
from datetime import datetime, timezone
from typing import Any

DEFAULT_PRICE_BY_SYMBOL = {
    "USDC": 1.0,
    "USDT": 1.0,
    "SOL": 182.0,
    "ETH": 3640.0,
    "WBTC": 67250.0,
    "JUP": 1.42,
    "RAY": 2.35,
    "BONK": 0.000032,
    "PYTH": 0.72,
    "ORCA": 3.18,
}


def parse_float(value: Any) -> float:
    if value is None:
        return 0.0
    try:
        return float(value)
    except (TypeError, ValueError):
        return 0.0


def clamp(value: float, min_value: float, max_value: float) -> float:
    if value < min_value:
        return min_value
    if value > max_value:
        return max_value
    return value


def isoformat_from_ms(timestamp_ms: Any) -> str | None:
    if timestamp_ms in (None, ""):
        return None
    try:
        value = int(timestamp_ms)
    except (TypeError, ValueError):
        return None

    return datetime.fromtimestamp(value / 1000.0, tz=timezone.utc).strftime(
        "%Y-%m-%dT%H:%M:%SZ"
    )


def iso_to_epoch(value: str | None) -> int | None:
    if not value:
        return None
    try:
        return int(datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).timestamp())
    except ValueError:
        return None


def round_float(value: float, digits: int = 8) -> float:
    return round(float(value), digits)


def stable_numeric_seed(text: str) -> int:
    digest = hashlib.sha256(text.encode("utf-8")).hexdigest()
    return (int(digest[:12], 16) % 900000000) + 1


def token_in_pair(pair: dict[str, Any], address: str) -> bool:
    return (
        (pair.get("baseToken") or {}).get("address") == address
        or (pair.get("quoteToken") or {}).get("address") == address
    )


def pair_passes_retention(
    pair: dict[str, Any],
    *,
    min_liquidity_usd: float,
    min_volume_24h_usd: float,
    required_seed_addresses: set[str],
) -> bool:
    liquidity_usd = parse_float((pair.get("liquidity") or {}).get("usd"))
    volume_24h_usd = parse_float((pair.get("volume") or {}).get("h24"))
    base_address = (pair.get("baseToken") or {}).get("address")
    quote_address = (pair.get("quoteToken") or {}).get("address")
    contains_required_seed = (
        base_address in required_seed_addresses or quote_address in required_seed_addresses
    )
    return (
        (liquidity_usd >= min_liquidity_usd and volume_24h_usd >= min_volume_24h_usd)
        or contains_required_seed
    )


def determine_snapshot_at(pairs: list[dict[str, Any]]) -> str:
    """Return the current UTC time as the snapshot timestamp.

    Previous implementation incorrectly used pairCreatedAt (pool deploy time)
    which reflects when pools were created on-chain, not when the snapshot
    was actually taken.
    """
    _ = pairs  # retained for call-site compatibility
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def collect_retained_pairs(
    pair_records: list[dict[str, Any]],
    *,
    min_liquidity_usd: float,
    min_volume_24h_usd: float,
    required_seed_addresses: set[str],
) -> list[dict[str, Any]]:
    retained_by_address: dict[str, dict[str, Any]] = {}

    for record in pair_records:
        for pair in record["response"]:
            pair_address = pair["pairAddress"]
            if not pair_passes_retention(
                pair,
                min_liquidity_usd=min_liquidity_usd,
                min_volume_24h_usd=min_volume_24h_usd,
                required_seed_addresses=required_seed_addresses,
            ):
                continue

            existing = retained_by_address.get(pair_address)
            if existing is None:
                retained_by_address[pair_address] = pair
                continue

            existing_score = parse_float((existing.get("liquidity") or {}).get("usd")) + parse_float(
                (existing.get("volume") or {}).get("h24")
            )
            candidate_score = parse_float((pair.get("liquidity") or {}).get("usd")) + parse_float(
                (pair.get("volume") or {}).get("h24")
            )
            if candidate_score > existing_score:
                retained_by_address[pair_address] = pair

    return sorted(retained_by_address.values(), key=lambda item: item["pairAddress"])


def build_market_stats(
    token_addresses: set[str],
    retained_pairs: list[dict[str, Any]],
) -> dict[str, dict[str, Any]]:
    stats = {
        address: {
            "pool_count": 0,
            "total_liquidity_usd": 0.0,
            "total_volume_24h_usd": 0.0,
            "base_count": 0,
            "quote_count": 0,
            "first_seen_at": None,
            "price_candidates": [],
        }
        for address in token_addresses
    }

    for pair in retained_pairs:
        pool_created_at = isoformat_from_ms(pair.get("pairCreatedAt"))
        price_usd = parse_float(pair.get("priceUsd"))
        liquidity_usd = parse_float((pair.get("liquidity") or {}).get("usd"))
        volume_24h_usd = parse_float((pair.get("volume") or {}).get("h24"))
        base_address = pair["baseToken"]["address"]
        quote_address = pair["quoteToken"]["address"]

        for token_address in (base_address, quote_address):
            if token_address not in stats:
                continue
            stats[token_address]["pool_count"] += 1
            stats[token_address]["total_liquidity_usd"] += liquidity_usd
            stats[token_address]["total_volume_24h_usd"] += volume_24h_usd
            seen_at = stats[token_address]["first_seen_at"]
            if pool_created_at and (seen_at is None or pool_created_at < seen_at):
                stats[token_address]["first_seen_at"] = pool_created_at

        if base_address in stats and price_usd > 0:
            stats[base_address]["base_count"] += 1
            stats[base_address]["price_candidates"].append(
                {
                    "price_usd": price_usd,
                    "weight": liquidity_usd + volume_24h_usd,
                    "quote_address": quote_address,
                }
            )

        if quote_address in stats:
            stats[quote_address]["quote_count"] += 1

    return stats


def select_token_price(
    *,
    address: str,
    symbol: str,
    is_quote: bool,
    stats: dict[str, Any],
    quote_seed_addresses: set[str],
) -> float:
    best_candidate = None
    for candidate in stats["price_candidates"]:
        weight = candidate["weight"]
        if candidate["quote_address"] in quote_seed_addresses:
            weight += 1_000_000_000
        if best_candidate is None or weight > best_candidate["weight"]:
            best_candidate = {
                "price_usd": candidate["price_usd"],
                "weight": weight,
            }

    if best_candidate is not None:
        return round_float(best_candidate["price_usd"])

    if symbol in DEFAULT_PRICE_BY_SYMBOL:
        return DEFAULT_PRICE_BY_SYMBOL[symbol]

    if is_quote or address in quote_seed_addresses:
        return 1.0

    return 0.01


def classify_tier(
    *,
    address: str,
    symbol: str,
    stats: dict[str, Any],
    required_seed_addresses: set[str],
    quote_seed_addresses: set[str],
) -> str:
    if (
        address in required_seed_addresses
        or address in quote_seed_addresses
        or symbol in {"USDC", "USDT", "SOL", "ETH", "WBTC"}
        or stats["total_liquidity_usd"] >= 500000
        or stats["total_volume_24h_usd"] >= 150000
        or stats["pool_count"] >= 3
    ):
        return "head"

    if (
        stats["total_liquidity_usd"] >= 50000
        or stats["total_volume_24h_usd"] >= 20000
        or stats["pool_count"] >= 2
    ):
        return "mid"

    return "tail"


def normalize_snapshot(
    *,
    chain_id: str,
    seeds: list[dict[str, Any]],
    jupiter_tokens_by_address: dict[str, dict[str, Any]],
    pair_records: list[dict[str, Any]],
    min_liquidity_usd: float,
    min_volume_24h_usd: float,
    warnings: list[str],
    snapshot_at_override: str | None = None,
) -> dict[str, Any]:
    seed_by_address = {seed["address"]: seed for seed in seeds}
    required_seed_addresses = {
        seed["address"] for seed in seeds if bool(seed.get("required"))
    }
    quote_seed_addresses = {
        seed["address"] for seed in seeds if seed.get("role") == "quote"
    }
    retained_pairs = collect_retained_pairs(
        pair_records,
        min_liquidity_usd=min_liquidity_usd,
        min_volume_24h_usd=min_volume_24h_usd,
        required_seed_addresses=required_seed_addresses,
    )
    snapshot_at = snapshot_at_override or determine_snapshot_at(retained_pairs)

    token_addresses = set(required_seed_addresses)
    dex_token_samples: dict[str, dict[str, Any]] = {}
    for pair in retained_pairs:
        for token_field in ("baseToken", "quoteToken"):
            token = pair[token_field]
            token_address = token["address"]
            token_addresses.add(token_address)
            dex_token_samples.setdefault(token_address, token)

    market_stats = build_market_stats(token_addresses, retained_pairs)

    normalized_tokens = []
    distilled_tokens = []
    for address in sorted(token_addresses):
        jupiter_token = jupiter_tokens_by_address.get(address, {})
        dex_token = dex_token_samples.get(address, {})
        seed = seed_by_address.get(address, {})
        symbol = (
            jupiter_token.get("symbol")
            or dex_token.get("symbol")
            or seed.get("symbol")
            or address[:8]
        )
        name = (
            jupiter_token.get("name")
            or dex_token.get("name")
            or seed.get("symbol")
            or symbol
        )
        stats = market_stats[address]
        is_quote = bool(seed.get("role") == "quote" or stats["quote_count"] > stats["base_count"])
        tier = classify_tier(
            address=address,
            symbol=symbol,
            stats=stats,
            required_seed_addresses=required_seed_addresses,
            quote_seed_addresses=quote_seed_addresses,
        )
        price_seed_usd = select_token_price(
            address=address,
            symbol=symbol,
            is_quote=is_quote,
            stats=stats,
            quote_seed_addresses=quote_seed_addresses,
        )
        source_tags = []
        if address in seed_by_address:
            source_tags.append("seed")
        if address in jupiter_tokens_by_address:
            source_tags.append("jupiter")
        if address in dex_token_samples:
            source_tags.append("dexscreener")

        first_seen_at = stats["first_seen_at"] or snapshot_at
        normalized_token = {
            "chain_id": chain_id,
            "address": address,
            "symbol": symbol,
            "name": name,
            "decimals": jupiter_token.get("decimals"),
            "logo_uri": jupiter_token.get("icon") or jupiter_token.get("logoURI"),
            "is_verified": bool(
                jupiter_token.get("verified")
                or "verified" in (jupiter_token.get("tags") or [])
            ),
            "source_tags": source_tags,
            "first_seen_at": first_seen_at,
            "snapshot_at": snapshot_at,
        }
        normalized_tokens.append(normalized_token)

        distilled_token = {
            "address": address,
            "symbol": symbol,
            "name": name,
            "chain_id": chain_id,
            "tier": tier,
            "is_quote": is_quote,
            "price_seed_usd": round_float(price_seed_usd),
            "source_tags": source_tags,
            "snapshot_at": snapshot_at,
        }
        if normalized_token["decimals"] is not None:
            distilled_token["decimals"] = normalized_token["decimals"]
        if normalized_token["logo_uri"]:
            distilled_token["logo_uri"] = normalized_token["logo_uri"]
        if normalized_token["is_verified"]:
            distilled_token["is_verified"] = True
        distilled_tokens.append(distilled_token)

    max_liquidity = max(
        [parse_float((pair.get("liquidity") or {}).get("usd")) for pair in retained_pairs] or [1.0]
    )
    max_volume = max(
        [parse_float((pair.get("volume") or {}).get("h24")) for pair in retained_pairs] or [1.0]
    )
    tier_by_address = {
        token["address"]: token["tier"] for token in distilled_tokens
    }
    snapshot_epoch = iso_to_epoch(snapshot_at) or 0

    normalized_pools = []
    distilled_pools = []
    for pair in retained_pairs:
        pair_created_at = isoformat_from_ms(pair.get("pairCreatedAt"))
        pair_created_epoch = iso_to_epoch(pair_created_at)
        age_hours = 24 + (stable_numeric_seed(pair["pairAddress"]) % 720)
        if pair_created_epoch is not None and snapshot_epoch >= pair_created_epoch:
            age_hours = max(1, int((snapshot_epoch - pair_created_epoch) / 3600))

        liquidity_usd = parse_float((pair.get("liquidity") or {}).get("usd"))
        volume_24h_usd = parse_float((pair.get("volume") or {}).get("h24"))
        liquidity_component = liquidity_usd / max_liquidity if max_liquidity > 0 else 0.0
        volume_component = volume_24h_usd / max_volume if max_volume > 0 else 0.0
        base_tier = tier_by_address.get(pair["baseToken"]["address"], "tail")
        tier_bonus = {
            "head": 0.10,
            "mid": 0.18,
            "tail": 0.26,
        }[base_tier]

        normalized_pool = {
            "chain_id": pair.get("chainId") or chain_id,
            "pool_address": pair["pairAddress"],
            "dex_id": pair.get("dexId") or "unknown",
            "base_token_address": pair["baseToken"]["address"],
            "quote_token_address": pair["quoteToken"]["address"],
            "price_usd": round_float(parse_float(pair.get("priceUsd"))),
            "liquidity_usd": round_float(liquidity_usd, 2),
            "volume_24h_usd": round_float(volume_24h_usd, 2),
            "fdv": round_float(parse_float(pair.get("fdv")), 2),
            "pair_created_at": pair_created_at,
            "labels": pair.get("labels") or [],
            "source_tags": ["dexscreener"],
            "snapshot_at": snapshot_at,
        }
        normalized_pools.append(normalized_pool)

        distilled_pools.append(
            {
                "address": normalized_pool["pool_address"],
                "token_base_address": normalized_pool["base_token_address"],
                "token_quote_address": normalized_pool["quote_token_address"],
                "price_usd": normalized_pool["price_usd"],
                "liquidity_usd": normalized_pool["liquidity_usd"],
                "volume_24h_usd": normalized_pool["volume_24h_usd"],
                "heat_score": round_float(
                    clamp(0.15 + (liquidity_component * 0.55) + (volume_component * 0.30), 0.15, 1.50),
                    4,
                ),
                "volatility_score": round_float(
                    clamp(0.12 + tier_bonus + min(0.45, volume_24h_usd / max(1.0, liquidity_usd + 1.0)), 0.12, 0.95),
                    4,
                ),
                "age_hours": age_hours,
                "numeric_seed": stable_numeric_seed(normalized_pool["pool_address"]),
                "dex_id": normalized_pool["dex_id"],
                "source_tags": ["dexscreener"],
                "snapshot_at": snapshot_at,
            }
        )

    return {
        "snapshot_at": snapshot_at,
        "warnings": list(warnings),
        "normalized_tokens": sorted(normalized_tokens, key=lambda item: item["address"]),
        "normalized_pools": sorted(normalized_pools, key=lambda item: item["pool_address"]),
        "distilled_tokens": sorted(distilled_tokens, key=lambda item: item["address"]),
        "distilled_pools": sorted(distilled_pools, key=lambda item: item["address"]),
    }
