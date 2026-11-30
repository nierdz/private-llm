#!/usr/bin/env bash
# Opens a sub-shell where `openstack` runs without any KeePassXC prompt (`make os-shell`).
#
# The vault is decrypted once to request a Keystone token; only that token is exported in
# the sub-shell. The OpenStack password and the OVH API keys never leave the command
# substitution below. The token is revoked when the sub-shell exits (Infomaniak tokens are
# otherwise valid for 7 days). Do not start a coding agent from the sub-shell: it would
# inherit the token.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export ANSIBLE_VAULT_PASSWORD_FILE="${ANSIBLE_VAULT_PASSWORD_FILE:-${repo}/scripts/vault-pass-keepassxc.sh}"

if [[ -n "${PRIVATE_LLM_OS_SHELL:-}" ]]; then
  echo "Already in an OpenStack shell (token valid until ${PRIVATE_LLM_OS_SHELL})" >&2
  exit 1
fi

secrets="$("${repo}/venv/bin/ansible-vault" view "${repo}/secrets/terraform.env")"
# The credentials are only exported in this subshell, which prints the token and the
# non-secret connection settings as shell assignments.
exports="$(
  set -a
  # shellcheck source=/dev/null
  source <(printf '%s\n' "${secrets}")
  set +a
  "${repo}/venv/bin/openstack" token issue --format shell --prefix token_ \
    --column expires --column id --column project_id || exit 1
  printf 'auth_url=%q\nregion=%q\ninterface=%q\n' \
    "${OS_AUTH_URL}" "${OS_REGION_NAME:-}" "${OS_INTERFACE:-public}"
)"
unset secrets

token_expires="" token_id="" token_project_id="" auth_url="" region="" interface=""
eval "${exports}"
unset exports

# Drop any inherited OpenStack setting (OS_CLOUD, ...) that would compete with the token.
while IFS= read -r var; do
  unset "${var}"
done < <(compgen -e | grep '^OS_' || true)

export OS_AUTH_TYPE=v3token
export OS_TOKEN="${token_id}"
export OS_AUTH_URL="${auth_url}"
export OS_PROJECT_ID="${token_project_id}"
export OS_REGION_NAME="${region}"
export OS_INTERFACE="${interface}"
export OS_IDENTITY_API_VERSION=3
# Also tells scripts/bin/openstack to use the token instead of decrypting the vault.
export PRIVATE_LLM_OS_SHELL="${token_expires}"
unset token_id MAKEFLAGS MAKELEVEL MFLAGS

# A token can revoke itself. Runs on any exit, including a closed terminal (SIGHUP);
# only a SIGKILL leaves the token valid until it expires.
revoke_token() {
  set +e
  if "${repo}/venv/bin/openstack" token revoke "${OS_TOKEN}" >/dev/null 2>&1; then
    echo "OpenStack token revoked." >&2
  else
    echo "WARNING: could not revoke the OpenStack token, valid until ${token_expires}." >&2
  fi
}
trap revoke_token EXIT
trap 'exit 129' HUP
trap 'exit 143' TERM

cat >&2 <<EOF
OpenStack shell: 'openstack ...' needs no password until ${token_expires},
or until you 'exit', which revokes the token.
Do not start a coding agent from this shell.
EOF
# Not exec'd: this script must outlive the sub-shell to revoke the token.
"${SHELL:-/bin/bash}" -i || true
