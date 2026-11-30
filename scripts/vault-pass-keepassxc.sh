#!/usr/bin/env bash
# ansible-vault password script: print the vault password stored in KeePassXC.
#
# The KeePassXC database password is always read from the terminal, so the vault
# cannot be opened by a process without one (CI jobs, AI coding agents, ...).
# Configuration (see .envrc.local.example):
#   KEEPASSXC_DB           path of the KeePassXC database (required)
#   KEEPASSXC_VAULT_ENTRY  entry holding the vault password (default: private-llm-ansible-vault)
#   KEEPASSXC_CLI_ARGS     extra unlock options, e.g. "--key-file /path/to/key.keyx"
set -euo pipefail

: "${KEEPASSXC_DB:?Set KEEPASSXC_DB to the path of your KeePassXC database (see .envrc.local.example)}"
entry="${KEEPASSXC_VAULT_ENTRY:-private-llm-ansible-vault}"

if ! { : </dev/tty; } 2>/dev/null; then
  echo "ERROR: the vault can only be opened from an interactive terminal" >&2
  exit 1
fi

# Ansible captures stderr, so the unlock prompt is written to the terminal directly.
# shellcheck disable=SC2086 # KEEPASSXC_CLI_ARGS may hold several options.
exec keepassxc-cli show --show-protected --attributes Password ${KEEPASSXC_CLI_ARGS:-} \
  "${KEEPASSXC_DB}" "${entry}" </dev/tty 2>/dev/tty
