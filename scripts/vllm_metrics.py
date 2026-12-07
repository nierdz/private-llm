#!/usr/bin/env python
"""Summarize the vLLM /metrics endpoint (Prometheus text format on stdin).

Caddy does not forward /metrics, so it is read from the instance itself:

    make metrics

Metric names and scales follow the pinned vLLM version (checked against v0.34.0):
vllm:kv_cache_usage_perc is a 0-1 gauge; counters (prefix cache, tokens, spec decode) are
exposed with the Prometheus _total suffix and are cumulative since the vLLM process
started; the _sum/_count of the latency histograms give the running mean. Missing
metrics print "-".

    make metrics-watch

sends two samples separated by a "@@SAMPLE@@" marker line; --diff --interval reports the
rates over the interval (throughput, hit rate, mean latency) instead of the cumulatives,
which mix the whole process lifetime and bury what the server is doing right now.
"""

import argparse
import math
import re
import sys

Samples = dict[str, list[tuple[str, float]]]

DASH = "-"

# Line the two samples of a --diff run are separated by (emitted by `make metrics-watch`).
SAMPLE_MARKER = "@@SAMPLE@@"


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


def has_vllm(samples: Samples) -> bool:
    return any(name.startswith("vllm:") for name in samples)


def first(samples: Samples, name: str) -> float | None:
    """First value of a metric; one deployment reports one value per metric."""
    values = samples.get(name)
    return values[0][1] if values else None


def delta(old: Samples, new: Samples, name: str) -> float | None:
    """Increase of a counter between the two samples; None if missing or reset."""
    before, after = first(old, name), first(new, name)
    if before is None or after is None or after < before:
        return None
    return after - before


def mean(samples: Samples, base: str) -> float | None:
    """Running mean of a histogram, from its _sum and _count samples."""
    total, count = first(samples, f"{base}_sum"), first(samples, f"{base}_count")
    if total is None or count is None or count <= 0:
        return None
    return total / count


def mean_delta(old: Samples, new: Samples, base: str) -> float | None:
    """Mean of a histogram over the interval, from the _sum and _count deltas."""
    return ratio(delta(old, new, f"{base}_sum"), delta(old, new, f"{base}_count"))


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


def rate(value: float | None, interval: float) -> float | None:
    return None if value is None else value / interval


def rate_line(value: float | None) -> str:
    return DASH if value is None else f"{value:.1f} tokens/s"


def tokens_per_second(per_output_token: float | None) -> str:
    return seconds(per_output_token) + (
        f" ({1 / per_output_token:.1f} tokens/s)" if per_output_token else ""
    )


def requests_line(samples: Samples) -> str:
    running = first(samples, "vllm:num_requests_running")
    waiting = first(samples, "vllm:num_requests_waiting")
    return f"{count(running)} running, {count(waiting)} waiting"


def prefix_cache_line(hits: float | None, queries: float | None, empty: str = "no queries yet") -> str:
    if queries is None:
        return DASH
    if queries == 0:
        return empty
    return f"{pct(ratio(hits, queries))} ({count(hits)} / {count(queries)} tokens)"


def spec_decode_per_draft(accepted: float | None, drafts: float | None) -> str:
    if accepted is None or drafts is None or drafts == 0:
        return DASH
    return f"{accepted / drafts:.2f} accepted tokens"


def positions_of(samples: Samples) -> dict[int, float]:
    """Accepted tokens per draft position, from the labelled samples."""
    pattern = re.compile(r'position="(\d+)"')
    found: dict[int, float] = {}
    for labels, value in samples.get("vllm:spec_decode_num_accepted_tokens_per_pos_total", ()):
        match = pattern.search(labels)
        if match:
            found[int(match.group(1))] = value
    return found


def by_position(values: dict[int, float], drafts: float | None) -> str:
    """Share of the drafts accepted at each draft position (0-based)."""
    if not values or drafts is None or drafts == 0:
        return DASH
    return "  ".join(f"pos{pos} {value / drafts * 100:.1f} %" for pos, value in sorted(values.items()))


def split_samples(text: str) -> list[str]:
    """Split the input into its sample blocks, on the marker line."""
    blocks, current = [], []
    for line in text.splitlines():
        if line.strip() == SAMPLE_MARKER:
            blocks.append("\n".join(current))
            current = []
        else:
            current.append(line)
    blocks.append("\n".join(current))
    return [block for block in blocks if block.strip()]


def cumulative_lines(samples: Samples) -> list[tuple[str, str]]:
    kv = first(samples, "vllm:kv_cache_usage_perc")
    queries = first(samples, "vllm:prefix_cache_queries_total")
    hits = first(samples, "vllm:prefix_cache_hits_total")
    drafts = first(samples, "vllm:spec_decode_num_drafts_total")
    draft_tokens = first(samples, "vllm:spec_decode_num_draft_tokens_total")
    accepted = first(samples, "vllm:spec_decode_num_accepted_tokens_total")
    prompt = first(samples, "vllm:prompt_tokens_total")
    generated = first(samples, "vllm:generation_tokens_total")

    return [
        # A gauge of the running requests: 0 when idle, even with a warm prefix cache.
        ("KV cache usage (now)", pct(kv)),
        ("Prefix cache hit rate", prefix_cache_line(hits, queries)),
        ("Spec decode per draft", spec_decode_per_draft(accepted, drafts)),
        ("Spec decode acceptance", pct(ratio(accepted, draft_tokens))),
        ("Spec decode by position", by_position(positions_of(samples), drafts)),
        ("Requests", requests_line(samples)),
        ("Mean time to first token", seconds(mean(samples, "vllm:time_to_first_token_seconds"))),
        (
            "Mean time per output token",
            tokens_per_second(mean(samples, "vllm:request_time_per_output_token_seconds")),
        ),
        ("Mean e2e latency", seconds(mean(samples, "vllm:e2e_request_latency_seconds"))),
        ("Prompt / generated", f"{count(prompt)} / {count(generated)} tokens"),
    ]


def delta_lines(old: Samples, new: Samples, interval: float) -> list[tuple[str, str]]:
    queries = delta(old, new, "vllm:prefix_cache_queries_total")
    hits = delta(old, new, "vllm:prefix_cache_hits_total")
    drafts = delta(old, new, "vllm:spec_decode_num_drafts_total")
    draft_tokens = delta(old, new, "vllm:spec_decode_num_draft_tokens_total")
    accepted = delta(old, new, "vllm:spec_decode_num_accepted_tokens_total")
    prompt = delta(old, new, "vllm:prompt_tokens_total")
    cached = delta(old, new, "vllm:prompt_tokens_cached_total")
    # prompt_tokens_total includes the tokens the prefix cache served; only the remainder
    # (total - cached) was actually computed.
    computed_prompt = prompt - cached if prompt is not None and cached is not None else prompt
    before, after = positions_of(old), positions_of(new)
    positions = {pos: after[pos] - value for pos, value in before.items() if pos in after and after[pos] >= value}

    return [
        ("KV cache usage (now)", pct(first(new, "vllm:kv_cache_usage_perc"))),
        ("Prefix cache hit rate", prefix_cache_line(hits, queries, "no queries in the interval")),
        ("Spec decode per draft", spec_decode_per_draft(accepted, drafts)),
        ("Spec decode acceptance", pct(ratio(accepted, draft_tokens))),
        ("Spec decode by position", by_position(positions, drafts)),
        ("Requests", requests_line(new)),
        ("Prompt throughput", rate_line(rate(computed_prompt, interval))),
        ("Generated throughput", rate_line(rate(delta(old, new, "vllm:generation_tokens_total"), interval))),
        ("Mean time to first token", seconds(mean_delta(old, new, "vllm:time_to_first_token_seconds"))),
        (
            "Mean time per output token",
            tokens_per_second(mean_delta(old, new, "vllm:request_time_per_output_token_seconds")),
        ),
        ("Mean e2e latency", seconds(mean_delta(old, new, "vllm:e2e_request_latency_seconds"))),
    ]


def main() -> int:
    parser = argparse.ArgumentParser(description="Summarize the vLLM /metrics endpoint.")
    parser.add_argument(
        "--diff",
        action="store_true",
        help=f"report the rates between the two samples separated by {SAMPLE_MARKER}",
    )
    parser.add_argument("--interval", type=float, default=0, help="seconds between the two samples (with --diff)")
    args = parser.parse_args()

    text = sys.stdin.read()
    if args.diff:
        if args.interval <= 0:
            parser.error("--diff requires --interval")
        blocks = split_samples(text)
        if not blocks:
            print("No vllm: metrics in the input: is the vLLM container running?", file=sys.stderr)
            return 1
        if len(blocks) != 2:
            print(f"Expected two samples separated by {SAMPLE_MARKER!r}, got {len(blocks)}.", file=sys.stderr)
            return 1
        old, new = parse(blocks[0]), parse(blocks[1])
        if not has_vllm(old) or not has_vllm(new):
            print("No vllm: metrics in the input: is the vLLM container running?", file=sys.stderr)
            return 1
        lines = delta_lines(old, new, args.interval)
        header = f"vLLM metrics (over the last {args.interval:g} s)"
    else:
        samples = parse(text)
        if not has_vllm(samples):
            print("No vllm: metrics in the input: is the vLLM container running?", file=sys.stderr)
            return 1
        lines = cumulative_lines(samples)
        header = "vLLM metrics (counters cumulative since the vLLM process started)"

    print(header)
    width = max(len(label) for label, _ in lines)
    for label, value in lines:
        print(f"{label:<{width}}  {value}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
