"""Validation helpers for snapshot_builder."""

from __future__ import annotations

from typing import Any

from snapshot_builder.lib.http import FetchError


class SnapshotValidationError(FetchError):
    """Raised when a built snapshot violates the distilled contract."""


def validate_snapshot(
    *,
    seeds: list[dict[str, Any]],
    distilled_tokens: list[dict[str, Any]],
    distilled_pools: list[dict[str, Any]],
) -> None:
    token_addresses = {token["address"] for token in distilled_tokens}
    required_seed_addresses = {
        seed["address"] for seed in seeds if bool(seed.get("required"))
    }

    missing_required = sorted(required_seed_addresses - token_addresses)
    if missing_required:
        raise SnapshotValidationError(
            "snapshot validation failed: missing required seed tokens: "
            + ", ".join(missing_required)
        )

    if not distilled_pools:
        raise SnapshotValidationError(
            "snapshot validation failed: retained pool count must be > 0"
        )

    for pool in distilled_pools:
        if pool["token_base_address"] not in token_addresses:
            raise SnapshotValidationError(
                "snapshot validation failed: pool references missing base token: "
                + pool["address"]
            )
        if pool["token_quote_address"] not in token_addresses:
            raise SnapshotValidationError(
                "snapshot validation failed: pool references missing quote token: "
                + pool["address"]
            )
