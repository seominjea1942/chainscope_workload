"""Jupiter token metadata fetchers."""

from __future__ import annotations

import json
import os
import urllib.parse
from pathlib import Path
from typing import Any

from snapshot_builder.lib.http import FetchError, fetch_json, read_json_fixture

DEFAULT_BASE_URL = os.environ.get("JUPITER_BASE_URL", "https://lite-api.jup.ag")


def validate_tokens_payload(payload: Any) -> list[dict[str, Any]]:
    if not isinstance(payload, list):
        raise FetchError("invalid Jupiter token payload: expected a JSON array")

    validated: list[dict[str, Any]] = []
    for item in payload:
        if not isinstance(item, dict):
            raise FetchError("invalid Jupiter token payload: items must be JSON objects")
        if not item.get("id"):
            raise FetchError("invalid Jupiter token payload: token is missing id")
        validated.append(item)

    return validated


def fetch_tokens(
    addresses: list[str],
    *,
    fixture_path: str | None,
    timeout_s: float,
    max_retries: int,
    raw_output_path: str | Path,
) -> dict[str, dict[str, Any]]:
    if fixture_path:
        payload = read_json_fixture(fixture_path)
    else:
        payload: list[dict[str, Any]] = []
        api_key = os.environ.get("JUPITER_API_KEY")
        headers = {"x-api-key": api_key} if api_key else None
        for address in addresses:
            url = (
                f"{DEFAULT_BASE_URL}/tokens/v2/search?"
                + urllib.parse.urlencode({"query": address})
            )
            response = fetch_json(
                url,
                timeout_s=timeout_s,
                max_retries=max_retries,
                headers=headers,
            )
            if not isinstance(response, list):
                raise FetchError("invalid Jupiter token payload: expected a JSON array")
            payload.extend(response)

    validated = validate_tokens_payload(payload)
    with Path(raw_output_path).open("w", encoding="utf-8") as fh:
        json.dump(validated, fh, indent=2)
        fh.write("\n")

    requested = set(addresses)
    metadata: dict[str, dict[str, Any]] = {}
    for token in validated:
        address = token["id"]
        if address in requested and address not in metadata:
            metadata[address] = token

    return metadata
