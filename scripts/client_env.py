#!/usr/bin/env python
"""Print the shell exports needed to point a coding agent at the private LLM.

vLLM serves both an OpenAI-compatible API (/v1/chat/completions) and an
Anthropic-compatible API (/v1/messages); agents read one set of variables or the other.

Reads the decrypted vault YAML from stdin, so the API key never touches disk.
The model name is read from the Ansible variables, so it is defined in one place.
Usage: ansible-vault view vault.yml | \
    python client_env.py --domain ia.igln.fr --vars-file group_vars/all/main.yml
"""

import argparse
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
