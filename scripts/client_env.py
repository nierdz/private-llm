#!/usr/bin/env python
"""Print the shell exports needed to point a coding agent at the private LLM.

vLLM serves both an OpenAI-compatible API (/v1/chat/completions) and an
Anthropic-compatible API (/v1/messages); agents read one set of variables or the other.

Reads the decrypted vault YAML from stdin, so the API key never touches disk.
The model name is read from the Ansible variables, so it is defined in one place.
Usage: ansible-vault view vault.yml | \
    python client_env.py --domain ia.igln.fr --vars-file group_vars/all/main.yml

With --qwen-settings, prints a Qwen Code settings.json instead. It holds no secret (Qwen Code
reads the key from OPENAI_API_KEY), so stdin is not read.
"""

import argparse
import json
import shlex
import sys
from pathlib import Path

import yaml


def served_model_name(vars_file: Path) -> str | None:
    """Return vllm_served_model_name from an Ansible vars file, if it is a literal."""
    variables = yaml.safe_load(vars_file.read_text()) or {}
    name = variables.get("vllm_served_model_name")
    if not isinstance(name, str) or "{{" in name:
        return None
    return name


def max_model_len(vars_file: Path) -> int | None:
    """Return vllm_max_model_len from an Ansible vars file, if it is a literal integer."""
    variables = yaml.safe_load(vars_file.read_text()) or {}
    length = variables.get("vllm_max_model_len")
    return length if isinstance(length, int) else None


def qwen_code_settings(domain: str, model: str, context_window: int) -> dict:
    """~/.qwen/settings.json for Qwen Code (https://github.com/QwenLM/qwen-code)."""
    return {
        "modelProviders": {
            "openai": [
                {
                    "id": model,
                    "name": model,
                    "baseUrl": f"https://{domain}/v1",
                    # The key stays in the environment (make client-env), never in the file.
                    "envKey": "OPENAI_API_KEY",
                    "wireApi": "chat-completions",
                    "generationConfig": {
                        "contextWindowSize": context_window,
                        "extra_body": {"enable_thinking": True},
                    },
                }
            ]
        },
        # Without it, Qwen Code asks to sign in to a Qwen account.
        "security": {"auth": {"selectedType": "openai"}},
        "model": {"name": model},
        # Usage statistics are sent by default.
        "privacy": {"usageStatisticsEnabled": False},
        # Followup suggestions re-send the whole conversation after each answer and miss the
        # prefix cache (measured with Qwen3.8-27B on 2x L4): ~2 min of GPU and the KV cache filled twice per turn.
        "ui": {"enableFollowupSuggestions": False},
        # Auto-memory runs an extraction agent after each turn: on the same setup it took ~6 min of
        # GPU (51k uncached prompt tokens, 8k thinking tokens) and slowed the next request.
        # Consolidation ("dream") is useless without it. QWEN.md still holds manual instructions.
        "memory": {"enableManagedAutoMemory": False, "enableManagedAutoDream": False},
    }


def openai_exports(domain: str, api_key: str, model: str) -> dict[str, str]:
    """Variables read by clients of the OpenAI Chat Completions API."""
    return {
        # OpenAI clients expect the /v1 suffix.
        "OPENAI_BASE_URL": f"https://{domain}/v1",
        "OPENAI_API_KEY": api_key,
        # Not part of the OpenAI SDKs, but read by some clients.
        "OPENAI_MODEL": model,
    }


def anthropic_exports(domain: str, api_key: str, model: str) -> dict[str, str]:
    """Variables read by clients of the Anthropic Messages API."""
    return {
        # Must NOT end with /v1: Anthropic clients append /v1/messages themselves.
        "ANTHROPIC_BASE_URL": f"https://{domain}",
        # Sent as "Authorization: Bearer", which vLLM checks against VLLM_API_KEY.
        "ANTHROPIC_AUTH_TOKEN": api_key,
        "ANTHROPIC_MODEL": model,
        # Some agents map tiers of models to separate names: serve the same model for all.
        "ANTHROPIC_DEFAULT_OPUS_MODEL": model,
        "ANTHROPIC_DEFAULT_SONNET_MODEL": model,
        "ANTHROPIC_DEFAULT_HAIKU_MODEL": model,
        # Disables telemetry, error reporting and update checks in agents that honour it.
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    }


API_EXPORTS = {"openai": openai_exports, "anthropic": anthropic_exports}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--domain", required=True, help="Public FQDN of the server")
    parser.add_argument(
        "--vars-file",
        type=Path,
        help="Ansible vars file defining vllm_served_model_name",
    )
    parser.add_argument("--model", help="Served model name (overrides --vars-file)")
    parser.add_argument(
        "--qwen-settings",
        action="store_true",
        help="Print a Qwen Code settings.json instead of the exports (needs --vars-file)",
    )
    parser.add_argument(
        "--api",
        choices=[*API_EXPORTS, "all"],
        default="all",
        help="Which API variables to print (default: all)",
    )
    args = parser.parse_args()

    model = args.model or (served_model_name(args.vars_file) if args.vars_file else None)
    if not model:
        print(
            "No model name: pass --model, or --vars-file with a literal vllm_served_model_name",
            file=sys.stderr,
        )
        return 1

    if args.qwen_settings:
        context_window = max_model_len(args.vars_file) if args.vars_file else None
        if not context_window:
            print("No context size: pass --vars-file with a literal vllm_max_model_len", file=sys.stderr)
            return 1
        print(json.dumps(qwen_code_settings(args.domain, model, context_window), indent=2))
        return 0

    secrets = yaml.safe_load(sys.stdin) or {}
    api_key = secrets.get("vault_vllm_api_key")
    if not api_key:
        print("vault_vllm_api_key not found in the vault file", file=sys.stderr)
        return 1

    apis = list(API_EXPORTS) if args.api == "all" else [args.api]
    for api in apis:
        print(f"# {api}-compatible API")
        for key, value in API_EXPORTS[api](args.domain, api_key, model).items():
            print(f"export {key}={shlex.quote(value)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
