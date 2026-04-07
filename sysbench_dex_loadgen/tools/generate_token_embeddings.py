#!/usr/bin/env python3

import argparse
import hashlib
import json
import math
import os
import time
import sys
import urllib.request
import urllib.error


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


def fetch_provider_embeddings(tokens: list[dict], model: str, batch_size: int, dim: int) -> list[str]:
    openrouter_api_key = os.environ.get("OPENROUTER_API_KEY")
    openai_api_key = os.environ.get("OPENAI_API_KEY")
    if openrouter_api_key:
        endpoint = "https://openrouter.ai/api/v1/embeddings"
        api_key = openrouter_api_key
        if "/" not in model:
            model = f"openai/{model}"
    elif openai_api_key:
        endpoint = "https://api.openai.com/v1/embeddings"
        api_key = openai_api_key
    else:
        raise RuntimeError("provider mode requires OPENROUTER_API_KEY or OPENAI_API_KEY")

    outputs: list[str] = []
    inputs = provider_inputs(tokens)
    for index in range(0, len(inputs), batch_size):
        batch = inputs[index:index + batch_size]
        payload_object = {"model": model, "input": batch}
        if endpoint == "https://openrouter.ai/api/v1/embeddings":
            payload_object["dimensions"] = dim
        payload = json.dumps(payload_object).encode("utf-8")

        headers = {
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        }
        if endpoint == "https://openrouter.ai/api/v1/embeddings":
            headers["HTTP-Referer"] = "https://github.com/pingcap/pov_projs/chainscope_workload"
            headers["X-Title"] = "chainscope_workload"

        request = urllib.request.Request(endpoint, data=payload, headers=headers, method="POST")
        body = None
        last_error = None
        for attempt in range(5):
            try:
                with urllib.request.urlopen(request, timeout=120) as response:
                    body = json.loads(response.read().decode("utf-8"))
                break
            except urllib.error.HTTPError as err:
                last_error = err
                response_body = err.read().decode("utf-8", errors="replace")
                if err.code not in (429, 500, 502, 503, 529) or attempt == 4:
                    raise RuntimeError(
                        f"embedding provider request failed with HTTP {err.code}: {response_body}"
                    ) from err
            except urllib.error.URLError as err:
                last_error = err
                if attempt == 4:
                    raise RuntimeError(f"embedding provider request failed: {err}") from err
            time.sleep(2 ** attempt)

        if body is None:
            raise RuntimeError(f"embedding provider request failed: {last_error}")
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

    vectors = fetch_provider_embeddings(tokens, model=args.model, batch_size=args.batch_size, dim=args.dim)
    rows = []
    for token, embedding in zip(tokens, vectors):
        rows.append({"address": token["address"], "embedding": embedding})
    json.dump(rows, sys.stdout)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
