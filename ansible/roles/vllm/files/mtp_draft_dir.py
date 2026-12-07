#!/usr/bin/env python3
"""Build a model directory holding only the files the MTP draft module needs.

vLLM loads the MTP module as a second model, from the same checkpoint: it goes through every
shard again although the module only uses a few of them. This directory links to those shards
and to the configuration files, and is passed to vLLM as the draft model.

The links are relative, so they resolve on the host and in the container alike. The index file
is left out on purpose: it lists every shard, and vLLM refuses to start if one is missing.

    mtp_draft_dir.py --check SNAPSHOT        exit 0 if the download is complete, 3 otherwise
    mtp_draft_dir.py SNAPSHOT DRAFT_DIR      create or update DRAFT_DIR ("changed" or "unchanged")
"""

import argparse
import json
import os
import re
import sys
from pathlib import Path

INDEX = "model.safetensors.index.json"
# Tensors read by vLLM's Qwen4 MTP module: its own, plus the embeddings and the output head.
MTP_TENSOR = re.compile(r"(^|\.)(mtp|embed_tokens|lm_head)\.")


def weight_map(snapshot: Path) -> dict[str, str]:
    """Return {tensor name: shard file name} from the checkpoint index."""
    return json.loads((snapshot / INDEX).read_text())["weight_map"]


def is_complete(snapshot: Path) -> bool:
    """Whether the configuration and every shard are there (links to finished downloads)."""
    if not (snapshot / INDEX).is_file() or not (snapshot / "config.json").is_file():
        return False
    return all((snapshot / shard).is_file() for shard in set(weight_map(snapshot).values()))


def wanted_links(snapshot: Path, draft: Path) -> dict[str, str]:
    """Return {file name: relative link target} for the draft directory."""
    tensors = weight_map(snapshot)
    if not any(re.search(r"(^|\.)mtp\.", name) for name in tensors):
        raise SystemExit(f"No MTP tensor in {snapshot / INDEX}: this checkpoint has no MTP module")
    shards = {shard for name, shard in tensors.items() if MTP_TENSOR.search(name)}
    names = {entry.name for entry in snapshot.iterdir() if entry.suffix != ".safetensors"}
    return {name: os.path.relpath(snapshot / name, draft) for name in (names - {INDEX}) | shards}


def sync(draft: Path, links: dict[str, str]) -> bool:
    """Make the directory hold exactly these links; return whether anything changed."""
    changed = not draft.is_dir()
    draft.mkdir(parents=True, exist_ok=True)
    for entry in list(draft.iterdir()):
        if not entry.is_symlink():
            raise SystemExit(f"{entry} is not a link: refusing to touch a directory not built by this script")
        if links.get(entry.name) != os.readlink(entry):
            entry.unlink()
            changed = True
    for name, target in links.items():
        if not (draft / name).is_symlink():
            (draft / name).symlink_to(target)
            changed = True
    return changed


def main() -> int:
    parser = argparse.ArgumentParser(description="Build the model directory of the MTP draft module.")
    parser.add_argument("--check", action="store_true", help="only check that the snapshot is complete")
    parser.add_argument("snapshot", type=Path, help="snapshot directory in the Hugging Face cache")
    parser.add_argument("draft", type=Path, nargs="?", help="directory to build")
    args = parser.parse_args()

    if args.check:
        return 0 if is_complete(args.snapshot) else 3
    if args.draft is None:
        parser.error("DRAFT_DIR is required without --check")
    if not is_complete(args.snapshot):
        print(f"Incomplete snapshot: {args.snapshot}", file=sys.stderr)
        return 3
    print("changed" if sync(args.draft, wanted_links(args.snapshot, args.draft)) else "unchanged")
    return 0


if __name__ == "__main__":
    sys.exit(main())
