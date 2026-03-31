"""DexScreener pool discovery fetchers."""

from __future__ import annotations

import json
import os
import urllib.parse
from pathlib import Path
from typing import Any

from snapshot_builder.lib.http import FetchError, fetch_json, read_json_fixture

DEFAULT_BASE_URL = os.environ.get("DEXSCREENER_BASE_URL", "https://api.dexscreener.com")


def validate_pairs_payload(payload: Any) -> list[dict[str, Any]]:
    if not isinstance(payload, list):
        raise FetchError("invalid DexScreener pairs payload: expected a JSON array")

    validated: list[dict[str, Any]] = []
    for pair in payload:
        if not isinstance(pair, dict):
            raise FetchError("invalid DexScreener pairs payload: items must be JSON objects")
        if not pair.get("pairAddress"):
            raise FetchError(
                "invalid DexScreener pairs payload: pair is missing pairAddress"
            )
        base_token = pair.get("baseToken")
        quote_token = pair.get("quoteToken")
        if not isinstance(base_token, dict) or not base_token.get("address"):
            raise FetchError(
                "invalid DexScreener pairs payload: pair is missing baseToken.address"
            )
        if not isinstance(quote_token, dict) or not quote_token.get("address"):
            raise FetchError(
                "invalid DexScreener pairs payload: pair is missing quoteToken.address"
            )
        validated.append(pair)

    return validated


def resolve_fixture_path(fixture_source: str | None, token_address: str) -> str | None:
    if not fixture_source:
        return None

    fixture_path = Path(fixture_source)
    if fixture_path.is_dir():
        return str(fixture_path / f"{token_address}.json")

    return str(fixture_path)


def fetch_pairs_for_token(
    chain_id: str,
    token_address: str,
    *,
    fixture_source: str | None,
    timeout_s: float,
    max_retries: int,
) -> list[dict[str, Any]]:
    fixture_path = resolve_fixture_path(fixture_source, token_address)
    if fixture_path:
        payload = read_json_fixture(fixture_path)
    else:
        escaped_chain = urllib.parse.quote(chain_id, safe="")
        escaped_token = urllib.parse.quote(token_address, safe="")
        url = f"{DEFAULT_BASE_URL}/token-pairs/v1/{escaped_chain}/{escaped_token}"
        payload = fetch_json(url, timeout_s=timeout_s, max_retries=max_retries)

    return validate_pairs_payload(payload)


def append_pairs_record(
    output_path: str | Path,
    *,
    token_address: str,
    depth: int,
    response: list[dict[str, Any]],
) -> None:
    record = {
        "depth": depth,
        "response": response,
        "token_address": token_address,
    }
    with Path(output_path).open("a", encoding="utf-8") as fh:
        json.dump(record, fh, sort_keys=True)
        fh.write("\n")
