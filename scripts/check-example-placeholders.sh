#!/usr/bin/env bash
# Fail if a *.example template holds what looks like a real secret.
# Keys that look secret (password, secret, token, key, tenant, username) must keep a
# placeholder value: empty, "" or changeme. Values are never printed.
set -euo pipefail

assignment_re='^[[:space:]]*(export[[:space:]]+)?([A-Za-z0-9_]+)[[:space:]]*[=:][[:space:]]*(.*)$'
secret_key_re='(password|secret|token|key|tenant|username)'
placeholder_re='^("changeme"|changeme|"")?$'

status=0
for file in "$@"; do
  line_number=0
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line_number=$((line_number + 1))
    [[ "${line}" =~ ^[[:space:]]*# ]] && continue
    [[ "${line}" =~ ${assignment_re} ]] || continue
    key="${BASH_REMATCH[2]}"
    value="${BASH_REMATCH[3]}"
    # Drop a trailing comment and trailing spaces.
    value="${value%%[[:space:]]#*}"
    value="${value%"${value##*[![:space:]]}"}"

    shopt -s nocasematch
    if [[ "${key}" =~ ${secret_key_re} && ! "${value}" =~ ${placeholder_re} ]]; then
      echo "ERROR: ${file}:${line_number}: ${key} must be empty or 'changeme' in a template" >&2
      status=1
    fi
    shopt -u nocasematch
  done <"${file}"
done
exit "${status}"
