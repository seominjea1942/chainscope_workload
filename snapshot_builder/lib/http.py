"""HTTP and fixture loading helpers for the snapshot builder."""

from __future__ import annotations

import json
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

DEFAULT_HEADERS = {
    "Accept": "application/json",
    "User-Agent": "chainscope-workload-snapshot-builder/0.1",
}


class FetchError(RuntimeError):
    """Raised when a source payload cannot be fetched or decoded safely."""


def read_json_fixture(path: str | Path) -> Any:
    fixture_path = Path(path)
    try:
        with fixture_path.open("r", encoding="utf-8") as fh:
            return json.load(fh)
    except FileNotFoundError as exc:
        raise FetchError(f"fixture not found: {fixture_path}") from exc
    except json.JSONDecodeError as exc:
        raise FetchError(f"fixture is not valid JSON: {fixture_path}: {exc}") from exc


def fetch_json(
    url: str,
    *,
    timeout_s: float,
    max_retries: int,
    headers: dict[str, str] | None = None,
) -> Any:
    merged_headers = dict(DEFAULT_HEADERS)
    merged_headers.update(headers or {})
    request = urllib.request.Request(url, headers=merged_headers)

    last_error: Exception | None = None
    for attempt in range(max_retries + 1):
        try:
            with urllib.request.urlopen(request, timeout=timeout_s) as response:
                return json.load(response)
        except (
            urllib.error.HTTPError,
            urllib.error.URLError,
            TimeoutError,
            json.JSONDecodeError,
        ) as exc:
            last_error = exc
            if attempt == max_retries:
                break
            time.sleep(min(0.25 * (2**attempt), 1.0))

    assert last_error is not None
    raise FetchError(f"failed to fetch {url}: {last_error}") from last_error
