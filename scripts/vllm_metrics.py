#!/usr/bin/env python
"""Summarize the vLLM /metrics endpoint (Prometheus text format on stdin).

Caddy does not forward /metrics, so it is read from the instance itself:

    make metrics

Metric names and scales follow the pinned vLLM version (checked against v0.34.0):
vllm:kv_cache_usage_perc is a 0-1 gauge; counters (prefix cache, tokens, spec decode) are
exposed with the Prometheus _total suffix and are cumulative since the vLLM process
started; the _sum/_count of the latency histograms give the running mean. Missing
metrics print "-".
"""

import math
import re
import sys

Samples = dict[str, list[tuple[str, float]]]

DASH = "-"


def parse(text: str) -> Samples:
    """Parse the Prometheus text exposition format into {name: [(labels, value), ...]}."""
    special = {"+Inf": math.inf, "-Inf": -math.inf, "NaN": math.nan}
    samples: Samples = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.rsplit(" ", 2)
        if len(parts) == 3:
            head, raw, _timestamp = parts
        elif len(parts) == 2:
            head, raw = parts
        else:
            continue
        name, _, labels = head.partition("{")
        if raw in special:
            value = special[raw]
        else:
            try:
                value = float(raw)
            except ValueError:
                continue
        samples.setdefault(name, []).append((labels, value))
    return samples


def first(samples: Samples, name: str) -> float | None:
    """First value of a metric; one deployment reports one value per metric."""
    values = samples.get(name)
    return values[0][1] if values else None


def mean(samples: Samples, base: str) -> float | None:
    """Running mean of a histogram, from its _sum and _count samples."""
    total, count = first(samples, f"{base}_sum"), first(samples, f"{base}_count")
    if total is None or count is None or count <= 0:
        return None
    return total / count


def ratio(part: float | None, whole: float | None) -> float | None:
    if part is None or whole is None or whole <= 0:
        return None
    return part / whole


def pct(fraction: float | None) -> str:
    return DASH if fraction is None else f"{fraction * 100:.1f} %"


def seconds(value: float | None) -> str:
    if value is None:
        return DASH
    return f"{value * 1000:.0f} ms" if value < 1 else f"{value:.1f} s"


def count(value: float | None) -> str:
    return DASH if value is None else f"{int(value):,}"


def prefix_cache_line(hits: float | None, queries: float | None) -> str:
    if queries is None:
        return DASH
    if queries == 0:
        return "no queries yet"
    return f"{pct(ratio(hits, queries))} ({count(hits)} / {count(queries)} tokens)"


def spec_decode_per_draft(accepted: float | None, drafts: float | None) -> str:
    if accepted is None or drafts is None or drafts == 0:
        return DASH
    return f"{accepted / drafts:.2f} accepted tokens"


def by_position(samples: Samples, drafts: float | None) -> str:
    """Share of the drafts accepted at each draft position (0-based)."""
    pattern = re.compile(r'position="(\d+)"')
    positions = []
    for labels, value in samples.get("vllm:spec_decode_num_accepted_tokens_per_pos_total", ()):
        match = pattern.search(labels)
        if match:
            positions.append((int(match.group(1)), value))
    if not positions or drafts is None or drafts == 0:
        return DASH
    return "  ".join(f"pos{pos} {value / drafts * 100:.1f} %" for pos, value in sorted(positions))


def main() -> int:
    samples = parse(sys.stdin.read())
    if not any(name.startswith("vllm:") for name in samples):
        print("No vllm: metrics in the input: is the vLLM container running?", file=sys.stderr)
        return 1

    kv = first(samples, "vllm:kv_cache_usage_perc")
    queries = first(samples, "vllm:prefix_cache_queries_total")
    hits = first(samples, "vllm:prefix_cache_hits_total")
    drafts = first(samples, "vllm:spec_decode_num_drafts_total")
    draft_tokens = first(samples, "vllm:spec_decode_num_draft_tokens_total")
    accepted = first(samples, "vllm:spec_decode_num_accepted_tokens_total")
    running = first(samples, "vllm:num_requests_running")
    waiting = first(samples, "vllm:num_requests_waiting")
    prompt = first(samples, "vllm:prompt_tokens_total")
    generated = first(samples, "vllm:generation_tokens_total")
    per_output_token = mean(samples, "vllm:request_time_per_output_token_seconds")

    lines = [
        # A gauge of the running requests: 0 when idle, even with a warm prefix cache.
        ("KV cache usage (now)", pct(kv)),
        ("Prefix cache hit rate", prefix_cache_line(hits, queries)),
        ("Spec decode per draft", spec_decode_per_draft(accepted, drafts)),
        ("Spec decode acceptance", pct(ratio(accepted, draft_tokens))),
        ("Spec decode by position", by_position(samples, drafts)),
        ("Requests", f"{count(running)} running, {count(waiting)} waiting"),
        ("Mean time to first token", seconds(mean(samples, "vllm:time_to_first_token_seconds"))),
        (
            "Mean time per output token",
            seconds(per_output_token) + (f" ({1 / per_output_token:.1f} tokens/s)" if per_output_token else ""),
        ),
        ("Mean e2e latency", seconds(mean(samples, "vllm:e2e_request_latency_seconds"))),
        ("Prompt / generated", f"{count(prompt)} / {count(generated)} tokens"),
    ]

    print("vLLM metrics (counters cumulative since the vLLM process started)")
    width = max(len(label) for label, _ in lines)
    for label, value in lines:
        print(f"{label:<{width}}  {value}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
