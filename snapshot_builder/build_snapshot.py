#!/usr/bin/env python3
"""Manual offline Solana DEX catalog snapshot builder."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
from typing import Any

PROJECT_ROOT = Path(__file__).resolve().parent.parent
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from snapshot_builder.lib.dexscreener import append_pairs_record, fetch_pairs_for_token
from snapshot_builder.lib.http import FetchError
from snapshot_builder.lib.jupiter import fetch_tokens
from snapshot_builder.lib.normalize import normalize_snapshot, parse_float
from snapshot_builder.lib.validate import validate_snapshot


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Build an offline Solana DEX catalog snapshot from Jupiter and "
            "DexScreener into raw, normalized, and distilled artifacts."
        )
    )
    parser.add_argument(
        "--output-dir",
        default="snapshot_builder/output",
        help="Directory for raw, normalized, and distilled artifacts.",
    )
    parser.add_argument(
        "--seed-config",
        default="snapshot_builder/config/seeds.json",
        help="Address-first JSON seed configuration.",
    )
    parser.add_argument(
        "--max-depth",
        type=int,
        default=2,
        help="Maximum DexScreener frontier expansion depth.",
    )
    parser.add_argument(
        "--min-liquidity-usd",
        type=float,
        default=10000.0,
        help="Minimum retained pool liquidity in USD.",
    )
    parser.add_argument(
        "--min-volume-24h-usd",
        type=float,
        default=5000.0,
        help="Minimum retained pool 24h volume in USD.",
    )
    parser.add_argument(
        "--request-timeout-s",
        type=float,
        default=20.0,
        help="HTTP request timeout in seconds.",
    )
    parser.add_argument(
        "--max-retries",
        type=int,
        default=2,
        help="Maximum retry count for HTTP requests.",
    )
    parser.add_argument(
        "--fixture-jupiter",
        help="Optional Jupiter fixture JSON file path.",
    )
    parser.add_argument(
        "--fixture-dexscreener",
        help="Optional DexScreener fixture file or directory path.",
    )
    parser.add_argument(
        "--allow-jupiter-miss",
        action="store_true",
        help="Allow DexScreener-only execution when Jupiter metadata is unavailable.",
    )
    parser.add_argument(
        "--snapshot-at",
        default=None,
        help="Override snapshot timestamp (ISO 8601, e.g. 2026-03-30T12:00:00Z). Useful for deterministic output.",
    )
    return parser


def ensure_output_layout(output_dir: str) -> None:
    root = Path(output_dir)
    for name in ("raw", "normalized", "distilled"):
        (root / name).mkdir(parents=True, exist_ok=True)


def load_seed_config(path: str) -> dict[str, Any]:
    config_path = Path(path)
    with config_path.open("r", encoding="utf-8") as fh:
        payload = json.load(fh)

    if not isinstance(payload, dict):
        raise FetchError("invalid seed config: expected a JSON object")

    chain_id = payload.get("chain_id")
    seeds = payload.get("seeds")
    if not isinstance(chain_id, str) or not chain_id:
        raise FetchError("invalid seed config: chain_id is required")
    if not isinstance(seeds, list) or not seeds:
        raise FetchError("invalid seed config: seeds must be a non-empty array")

    for seed in seeds:
        if not isinstance(seed, dict):
            raise FetchError("invalid seed config: seed entries must be objects")
        for field in ("symbol", "address", "role", "required"):
            if field not in seed:
                raise FetchError(f"invalid seed config: seed is missing {field}")

    return payload


def pair_passes_frontier_threshold(pair: dict[str, Any], args: argparse.Namespace) -> bool:
    liquidity_usd = parse_float((pair.get("liquidity") or {}).get("usd"))
    volume_24h_usd = parse_float((pair.get("volume") or {}).get("h24"))
    return (
        liquidity_usd >= args.min_liquidity_usd
        and volume_24h_usd >= args.min_volume_24h_usd
    )


def extract_pair_token_addresses(pair: dict[str, Any]) -> list[str]:
    return [
        pair["baseToken"]["address"],
        pair["quoteToken"]["address"],
    ]


def collect_next_frontier(
    pair_sets: list[list[dict[str, Any]]],
    *,
    args: argparse.Namespace,
    seen_pairs: set[str],
    excluded_tokens: set[str],
) -> list[str]:
    next_tokens: set[str] = set()
    for pairs in pair_sets:
        for pair in pairs:
            pair_address = pair["pairAddress"]
            if pair_address in seen_pairs:
                continue
            seen_pairs.add(pair_address)
            if not pair_passes_frontier_threshold(pair, args):
                continue
            for token_address in extract_pair_token_addresses(pair):
                if token_address not in excluded_tokens:
                    next_tokens.add(token_address)

    return sorted(next_tokens)


def run_frontier_expansion(
    *,
    args: argparse.Namespace,
    chain_id: str,
    seed_addresses: list[str],
    seed_records: list[dict[str, Any]],
    raw_dir: Path,
) -> list[dict[str, Any]]:
    frontier_path = raw_dir / "dexscreener_frontier_pairs.jsonl"
    if frontier_path.exists():
        frontier_path.unlink()

    seen_pairs: set[str] = set()
    queried_tokens = set(seed_addresses)
    current_frontier = collect_next_frontier(
        [record["response"] for record in seed_records],
        args=args,
        seen_pairs=seen_pairs,
        excluded_tokens=queried_tokens,
    )
    frontier_records: list[dict[str, Any]] = []

    for depth in range(1, args.max_depth + 1):
        if not current_frontier:
            break

        current_tokens = set(current_frontier)
        next_pair_sets: list[list[dict[str, Any]]] = []
        for token_address in current_frontier:
            pairs = fetch_pairs_with_artifact(
                chain_id=chain_id,
                token_address=token_address,
                args=args,
                raw_dir=raw_dir,
                stage=f"frontier_depth_{depth}",
            )
            append_pairs_record(
                frontier_path,
                token_address=token_address,
                depth=depth,
                response=pairs,
            )
            frontier_records.append(
                {
                    "depth": depth,
                    "token_address": token_address,
                    "response": pairs,
                }
            )
            next_pair_sets.append(pairs)

        queried_tokens.update(current_tokens)
        current_frontier = collect_next_frontier(
            next_pair_sets,
            args=args,
            seen_pairs=seen_pairs,
            excluded_tokens=queried_tokens | current_tokens,
        )

    return frontier_records


def write_failure_artifact(
    raw_dir: Path,
    *,
    source_name: str,
    error_message: str,
    extra: dict[str, Any] | None = None,
) -> None:
    payload = {
        "source": source_name,
        "error": error_message,
    }
    if extra:
        payload.update(extra)
    with (raw_dir / f"failed-{source_name}.json").open("w", encoding="utf-8") as fh:
        json.dump(payload, fh, indent=2, sort_keys=True)
        fh.write("\n")


def fetch_jupiter_metadata(
    *,
    args: argparse.Namespace,
    seed_addresses: list[str],
    raw_dir: Path,
) -> tuple[dict[str, dict[str, Any]], list[str]]:
    try:
        return (
            fetch_tokens(
                seed_addresses,
                fixture_path=args.fixture_jupiter,
                timeout_s=args.request_timeout_s,
                max_retries=args.max_retries,
                raw_output_path=raw_dir / "jupiter_tokens.json",
            ),
            [],
        )
    except FetchError as exc:
        write_failure_artifact(raw_dir, source_name="jupiter", error_message=str(exc))
        if args.allow_jupiter_miss:
            return {}, [f"Jupiter metadata unavailable: {exc}"]
        raise


def fetch_pairs_with_artifact(
    *,
    chain_id: str,
    token_address: str,
    args: argparse.Namespace,
    raw_dir: Path,
    stage: str,
) -> list[dict[str, Any]]:
    try:
        return fetch_pairs_for_token(
            chain_id,
            token_address,
            fixture_source=args.fixture_dexscreener,
            timeout_s=args.request_timeout_s,
            max_retries=args.max_retries,
        )
    except FetchError as exc:
        write_failure_artifact(
            raw_dir,
            source_name="dexscreener",
            error_message=str(exc),
            extra={
                "stage": stage,
                "token_address": token_address,
            },
        )
        raise


def run_seed_fetches(args: argparse.Namespace) -> dict[str, Any]:
    config = load_seed_config(args.seed_config)
    output_root = Path(args.output_dir)
    raw_dir = output_root / "raw"
    seed_addresses = [seed["address"] for seed in config["seeds"]]
    jupiter_tokens, warnings = fetch_jupiter_metadata(
        args=args,
        seed_addresses=seed_addresses,
        raw_dir=raw_dir,
    )

    seed_output = raw_dir / "dexscreener_seed_pairs.jsonl"
    if seed_output.exists():
        seed_output.unlink()

    seed_records = []
    for token_address in seed_addresses:
        pairs = fetch_pairs_with_artifact(
            chain_id=config["chain_id"],
            token_address=token_address,
            args=args,
            raw_dir=raw_dir,
            stage="seed",
        )
        append_pairs_record(
            seed_output,
            token_address=token_address,
            depth=0,
            response=pairs,
        )
        seed_records.append(
            {
                "depth": 0,
                "token_address": token_address,
                "response": pairs,
            }
        )

    frontier_records: list[dict[str, Any]] = []
    if args.max_depth > 0:
        frontier_records = run_frontier_expansion(
            args=args,
            chain_id=config["chain_id"],
            seed_addresses=seed_addresses,
            seed_records=seed_records,
            raw_dir=raw_dir,
        )

    return {
        "config": config,
        "jupiter_tokens": jupiter_tokens,
        "warnings": warnings,
        "pair_records": seed_records + frontier_records,
    }


def write_json_document(path: Path, payload: Any) -> None:
    with path.open("w", encoding="utf-8") as fh:
        json.dump(payload, fh, indent=2, sort_keys=False)
        fh.write("\n")


def write_jsonl(path: Path, rows: list[dict[str, Any]]) -> None:
    with path.open("w", encoding="utf-8") as fh:
        for row in rows:
            json.dump(row, fh, sort_keys=True)
            fh.write("\n")


def sha256_digest(path: Path) -> str:
    return "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest()


def emit_snapshot_artifacts(args: argparse.Namespace, fetch_state: dict[str, Any]) -> dict[str, Any]:
    output_root = Path(args.output_dir)
    normalized_dir = output_root / "normalized"
    distilled_dir = output_root / "distilled"
    config = fetch_state["config"]
    normalized = normalize_snapshot(
        chain_id=config["chain_id"],
        seeds=config["seeds"],
        jupiter_tokens_by_address=fetch_state["jupiter_tokens"],
        pair_records=fetch_state["pair_records"],
        min_liquidity_usd=args.min_liquidity_usd,
        min_volume_24h_usd=args.min_volume_24h_usd,
        warnings=fetch_state["warnings"],
        snapshot_at_override=getattr(args, "snapshot_at", None),
    )
    validate_snapshot(
        seeds=config["seeds"],
        distilled_tokens=normalized["distilled_tokens"],
        distilled_pools=normalized["distilled_pools"],
    )

    write_jsonl(normalized_dir / "tokens.jsonl", normalized["normalized_tokens"])
    write_jsonl(normalized_dir / "pools.jsonl", normalized["normalized_pools"])
    write_json_document(distilled_dir / "catalog_tokens.json", normalized["distilled_tokens"])
    write_json_document(distilled_dir / "catalog_pools.json", normalized["distilled_pools"])

    manifest = {
        "schema_version": "solana-dex-catalog.v1",
        "generated_at": normalized["snapshot_at"],
        "chain_id": config["chain_id"],
        "source_list": sorted(
            ["dexscreener"] + (["jupiter"] if fetch_state["jupiter_tokens"] else [])
        ),
        "seed_tokens": [seed["address"] for seed in config["seeds"]],
        "thresholds": {
            "max_depth": args.max_depth,
            "min_liquidity_usd": args.min_liquidity_usd,
            "min_volume_24h_usd": args.min_volume_24h_usd,
        },
        "builder_args": {
            "allow_jupiter_miss": bool(args.allow_jupiter_miss),
            "max_retries": args.max_retries,
            "request_timeout_s": args.request_timeout_s,
            "uses_fixture_jupiter": bool(args.fixture_jupiter),
            "uses_fixture_dexscreener": bool(args.fixture_dexscreener),
        },
        "counts": {
            "tokens": len(normalized["distilled_tokens"]),
            "pools": len(normalized["distilled_pools"]),
        },
        "warnings": normalized["warnings"],
        "digests": {},
    }
    manifest_path = distilled_dir / "manifest.json"
    write_json_document(manifest_path, manifest)

    manifest["digests"] = {
        "catalog_pools.json": sha256_digest(distilled_dir / "catalog_pools.json"),
        "catalog_tokens.json": sha256_digest(distilled_dir / "catalog_tokens.json"),
    }
    write_json_document(manifest_path, manifest)
    return manifest


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()
    ensure_output_layout(args.output_dir)
    fetch_state = run_seed_fetches(args)
    manifest = emit_snapshot_artifacts(args, fetch_state)
    print(
        "Snapshot builder complete: tokens=%d pools=%d warnings=%d"
        % (
            manifest["counts"]["tokens"],
            manifest["counts"]["pools"],
            len(manifest["warnings"]),
        )
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except FetchError as exc:
        raise SystemExit(str(exc))
