# private-llm

A disposable, private LLM. One command creates a GPU instance (2× NVIDIA L4) on the Infomaniak
Public Cloud, points `ia.igln.fr` at it (DNS hosted at OVHcloud) and serves Qwen3.8-27B (FP8)
with vLLM over HTTPS; another one destroys it.

Everything secret is encrypted with `ansible-vault`, so this repository can be public.

## Architecture

```text
Coding agent ─HTTPS + API key──> Caddy (TLS) ──> vLLM (Docker, GPU) ──> Qwen3.8-27B-FP8
                  ia.igln.fr          on an Infomaniak 2× L4 instance
                                      └─ persistent volume (LUKS): weights + TLS certificates
```

Two Terraform stacks keep the expensive-to-recreate data safe:

| Stack               | Contents                                     | Lifecycle                 |
| ------------------- | -------------------------------------------- | ------------------------- |
| `terraform/storage` | LUKS-encrypted block volume (model weights, certificates) | `make storage-apply`, rarely destroyed |
| `terraform/compute` | GPU instance, keypair, firewall, OVHcloud DNS A record | `make up` / `make down` |

A stopped instance keeps its resources reserved and may still be billed: always use `make down`
(destroy), not stop.

## Prerequisites

- `pyenv` (with its build dependencies), `make`, `openssl`, `curl`
- [KeePassXC](https://keepassxc.org/) with `keepassxc-cli`, and optionally `direnv`
- `terraform` >= 1.6 or OpenTofu (`TERRAFORM=tofu make ...`)
- An SSH key pair (default `~/.ssh/id_ed25519`)
- An Infomaniak Public Cloud project with GPUs enabled by support, and OVHcloud API credentials
  for the DNS zone: see [docs/infomaniak-setup.md](docs/infomaniak-setup.md)

## First setup

```bash
make install                                   # venv, Python packages (OpenStack CLI included), Galaxy collections, hooks
cp .envrc.local.example .envrc.local           # set KEEPASSXC_DB, then `direnv allow`
make vault-pass-init                           # generate the vault password in a KeePassXC entry
make vault-init                                # encrypted secret files, random API key and volume passphrase
make vault-edit FILE=secrets/terraform.env     # fill in the Infomaniak openrc values and OVH DNS credentials
make check-auth                                # check the OpenStack credentials
make gpu-flavors                               # check that support has enabled the GPU flavors
make storage-apply                             # one-off: create the persistent volume
```

The ansible-vault password only exists in your KeePassXC database: keep a backup of it.
Every command that decrypts a secret asks for the KeePassXC database password on the terminal
(`make up` asks twice: once for Terraform, once for Ansible).

## Daily usage

```bash
make up                                        # instance + DNS + full deployment (~15 min, first model download included)
eval "$(make client-env)"                      # export the client settings, then start your agent
make down                                      # destroy instance and DNS record, keep the volume
```

vLLM serves both an OpenAI-compatible and an Anthropic-compatible API, so any coding agent
supporting one of them can use the server. `make client-env` prints the variables for both
(`CLIENT_API=openai` or `CLIENT_API=anthropic` to print only one set):

| API | Endpoint | Variables |
| --- | -------- | --------- |
| OpenAI Chat Completions | `https://ia.igln.fr/v1/chat/completions` | `OPENAI_BASE_URL`, `OPENAI_API_KEY`, `OPENAI_MODEL` |
| Anthropic Messages | `https://ia.igln.fr/v1/messages` | `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_MODEL`, ... |

Agents configured through a file instead of the environment need the same three values: base URL,
API key (`vault_vllm_api_key`) and model name (`vllm_served_model_name`).

Parameters are read from the environment or the command line:

```bash
FLAVOR=nvl4-4-a16-ram32-disk80-perf2 VOLUME_SIZE=300 make up
SSH_ALLOWED_CIDRS='["203.0.113.0/24"]' make up   # SSH from a range instead of your current IP
ANSIBLE_TAGS=vllm ANSIBLE_ARGS=-vv make ansible-run   # re-run one role
```

Run `make help` for all targets. Main parameters:

| Variable            | Default       | Meaning                                    |
| ------------------- | ------------- | ------------------------------------------ |
| `FLAVOR`            | `nvl4-2-a16-ram32-disk80-perf2` | GPU flavor (`make gpu-flavors`); `disk0` root disks are too small |
| `IMAGE`             | `^Ubuntu 26\.04 LTS` | Regex of the base image name (most recent match) |
| `VOLUME_SIZE`       | `150`         | Persistent volume size in GB               |
| `VOLUME_TYPE`       | `CEPH_1_perf2` | Volume type (400 MB/s); empty = project default (`CEPH_1_perf1`, 200 MB/s) |
| `INSTANCE_NAME`     | `private-llm` | Instance name (also prefixes keypair and security group) |
| `DNS_ZONE`          | `igln.fr`     | OVH DNS zone                               |
| `DNS_SUBDOMAIN`     | `ia`          | A record name                              |
| `SSH_KEY`           | `~/.ssh/id_ed25519` | Private key (`.pub` is used for Terraform) |
| `SSH_ALLOWED_CIDRS` | `auto`        | JSON list of CIDRs allowed on SSH; `auto` = your current public IPv4 (`/32`) |
| `PUBLIC_IP_URL`     | `https://api.ipify.org` | Service used to detect your public IPv4 for `auto` |
| `HTTPS_ALLOWED_CIDRS` | `["0.0.0.0/0"]` | JSON list of CIDRs allowed on ports 80 and 443 |
| `ANSIBLE_TAGS`      | `all`         | Roles to run                               |
| `ANSIBLE_ARGS`      | `-v`          | Extra `ansible-playbook` arguments         |
| `CONFIRM`           | `no`          | Must be `yes` for `storage-destroy`        |
| `CLIENT_API`        | `all`         | Variables printed by `client-env`: `openai`, `anthropic` or `all` |
| `SERVICE`           | `vllm`        | Container whose logs `make logs` follows: `vllm` or `caddy` |

## Configuration

Model, context length and vLLM settings live in `ansible/group_vars/all/main.yml`
(`vllm_model`, `vllm_max_model_len`, `vllm_extra_args`, ...). On multi-GPU flavors the model is
split across all GPUs automatically (`vllm_tensor_parallel_size: auto`). A single L4 (24 GB) is too
small for this model: use at least two (48 GB). Flags needed by coding agents
(reasoning and tool-call parsers) are pinned in `ansible/roles/vllm/vars/main.yml`.

## Security notes

- The persistent volume is a LUKS2 container. Its passphrase (`vault_llm_volume_passphrase`) only lives
  in the vault: Ansible sends it to `cryptsetup` on stdin, it is never written to the instance, and
  the volume is not unlocked at boot. Once the instance is destroyed, the volume is unreadable.
  After a reboot of the instance, run `make ansible-run` to unlock it again; until then Docker
  cannot start (its data, images included, lives on the volume, and the mount point is immutable,
  so nothing lands on the root disk).
- The API is protected by a random key (`vault_vllm_api_key`) and TLS. Restrict `HTTPS_ALLOWED_CIDRS`
  to your IPs if you have a fixed one; keep port 80 open for Let's Encrypt, or switch Caddy to a DNS challenge.
- Prompts and code travel only between your machine and your Infomaniak instance, as long as your agent
  has no other model provider configured. Check your agent's own telemetry settings: `make client-env`
  only disables it for agents that honour `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC`.
- Pre-commit refuses to commit any file in `secrets/` or any `vault.yml` that is not vault-encrypted,
  and any `*.example` template whose secret-like keys hold something other than `changeme` or an empty value.
- gitleaks scans staged changes on every commit, and the whole history before every push.
- The vault password is never stored on disk: `scripts/vault-pass-keepassxc.sh` reads it from KeePassXC
  and requires an interactive terminal, so processes without one (AI coding agents, CI) cannot decrypt
  the secrets. For the same reason the OpenStack credentials are never exported by `.envrc`:
  `scripts/bin/openstack` decrypts them for each call only, and `make os-shell` exports nothing but a
  Keystone token in a sub-shell, revoked when it exits (do not start an agent from it).

## Development

```bash
make lint        # pre-commit hooks + ansible-lint
make secrets-scan  # gitleaks on the whole git history (also runs before every push)
make tf-fmt      # format Terraform
```
