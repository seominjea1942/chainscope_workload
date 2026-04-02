#!/usr/bin/env python3

import argparse
import hashlib
import json
import math
import os
import sys
import urllib.request


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate token embeddings for sysbench prepare")
    parser.add_argument("--mode", choices=["synthetic", "provider", "off"], required=True)
    parser.add_argument("--dim", type=int, default=1536)
    parser.add_argument("--model", default="text-embedding-3-small")
    parser.add_argument("--batch-size", type=int, default=64)
    parser.add_argument("--input-json")
    parser.add_argument("--input-file")
    args = parser.parse_args()
    if not args.input_json and not args.input_file:
      parser.error("one of --input-json or --input-file is required")
    return args


def load_tokens(args: argparse.Namespace) -> list[dict]:
    if args.input_json:
        return json.loads(args.input_json)
    with open(args.input_file, "r", encoding="utf-8") as handle:
        return json.load(handle)


def vector_literal(values: list[float]) -> str:
    return "[" + ",".join(f"{value:.6f}" for value in values) + "]"


def synthetic_embedding(token: dict, dim: int) -> str:
    seed_text = f"{token.get('address', '')}:{token.get('symbol', '')}:{token.get('name', '')}"
    seed = int(hashlib.sha256(seed_text.encode("utf-8")).hexdigest()[:16], 16)
    values = []
    for index in range(dim):
        angle = (seed * 0.00013) + ((index + 1) * 0.071)
        values.append(math.sin(angle) * math.cos(angle * 0.37))
    return vector_literal(values)


def provider_inputs(tokens: list[dict]) -> list[str]:
    rows = []
    for token in tokens:
        rows.append(
            "\n".join(
                [
                    f"symbol: {token.get('symbol', '')}",
                    f"name: {token.get('name', '')}",
                    f"address: {token.get('address', '')}",
                ]
            )
        )
    return rows


def fetch_provider_embeddings(tokens: list[dict], model: str, batch_size: int) -> list[str]:
    api_key = os.environ.get("OPENAI_API_KEY")
    if not api_key:
        raise RuntimeError("OPENAI_API_KEY is required for provider mode")

    outputs: list[str] = []
    inputs = provider_inputs(tokens)
    for index in range(0, len(inputs), batch_size):
        batch = inputs[index:index + batch_size]
        payload = json.dumps({"model": model, "input": batch}).encode("utf-8")
        request = urllib.request.Request(
            "https://api.openai.com/v1/embeddings",
            data=payload,
            headers={
                "Authorization": f"Bearer {api_key}",
                "Content-Type": "application/json",
            },
            method="POST",
        )
        with urllib.request.urlopen(request) as response:
            body = json.loads(response.read().decode("utf-8"))
        for row in body["data"]:
            outputs.append(vector_literal(row["embedding"]))
    return outputs


def main() -> int:
    args = parse_args()
    tokens = load_tokens(args)

    if args.mode == "off":
        json.dump([], sys.stdout)
        return 0

    if args.mode == "synthetic":
        rows = [
            {"address": token["address"], "embedding": synthetic_embedding(token, args.dim)}
            for token in tokens
        ]
        json.dump(rows, sys.stdout)
        return 0

    vectors = fetch_provider_embeddings(tokens, model=args.model, batch_size=args.batch_size)
    rows = []
    for token, embedding in zip(tokens, vectors):
        rows.append({"address": token["address"], "embedding": embedding})
    json.dump(rows, sys.stdout)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
