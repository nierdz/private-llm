#!/usr/bin/env bash
# Fail if any given file is not an ansible-vault encrypted file.
# Used by pre-commit to make sure no secret is ever committed in clear text.
set -euo pipefail

status=0
for file in "$@"; do
  first_line=""
  IFS= read -r first_line <"${file}" || true
  if [[ "${first_line}" != "\$ANSIBLE_VAULT;"* ]]; then
    echo "ERROR: ${file} is not encrypted with ansible-vault" >&2
    status=1
  fi
done
exit "${status}"
