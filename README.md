# private-llm

A disposable, private LLM. One command creates a GPU instance (4× NVIDIA L4) on the Infomaniak
Public Cloud, points `ia.igln.fr` at it (DNS hosted at OVHcloud) and serves Qwen4-35B-A3B (FP8)
with vLLM over HTTPS; another one destroys it.

Everything secret is encrypted with `ansible-vault`, so this repository can be public.

## Architecture

```text
Coding agent ─HTTPS + API key──> Caddy (TLS) ──> vLLM (Docker, GPU) ──> Qwen4-35B-A3B-FP8
                  ia.igln.fr          on an Infomaniak 4× L4 instance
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
- `packer` >= 1.16 (`make image`)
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
make image                                     # custom image: NVIDIA driver, Docker and toolkit preinstalled
```

The ansible-vault password only exists in your KeePassXC database: keep a backup of it.
Every command that decrypts a secret asks for the KeePassXC database password on the terminal
(`make up` asks twice: once for Terraform, once for Ansible).

## Daily usage

```bash
make up                                        # instance + DNS + full deployment (from the custom image)
eval "$(make client-env)"                      # export the client settings, then start your agent
make metrics                                   # key vLLM metrics: cache, spec decode, latency
make metrics-watch                             # key vLLM rates over an interval: hit rate, tokens/s, TTFT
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

### Recommended agent: Qwen Code

[Qwen Code](https://github.com/QwenLM/qwen-code) is tuned for Qwen models and talks Chat
Completions, the model's native API. Claude Code works through the Anthropic API but is built for
Claude: on the same audit of this repository, it took 57 minutes against about 12 for Qwen Code
(measured with Qwen3.8-27B on 2× L4).
Claude Code's per-turn system reminders also defeated vLLM's prefix cache on that model, and its auto
mode cannot run against a third-party endpoint.

Install it (tested with 0.29.1):

```bash
brew install qwen-code
```

Then generate its settings from the project values (served model name, context length, domain).
The API key is read from `OPENAI_API_KEY`, so it never lands in the file, and usage statistics, on
by default, are turned off, as are followup suggestions and auto-memory: both re-send the whole
conversation after each answer, which kept the GPUs busy for minutes with Qwen3.8-27B. This replaces the whole file,
settings made in Qwen Code included:

```bash
mkdir -p ~/.qwen && make qwen-settings > ~/.qwen/settings.json
```

Run it again after changing `vllm_served_model_name`, `vllm_max_model_len`, `DNS_SUBDOMAIN` or
`DNS_ZONE`. Start Qwen Code with:

```bash
eval "$(make client-env CLIENT_API=openai)" && qwen
```

`make image` builds a private image with Packer on a small CPU instance (a few cents), from
which `make up` skips the NVIDIA driver download, its install and the reboot. Rebuild it after
changing the NVIDIA or Docker settings, and from time to time for security updates; Terraform
uses the most recent one. Old images are deleted by hand (`openstack image list --private`).
To deploy from the stock Ubuntu image instead: `IMAGE='^Ubuntu 26\.04 LTS' IMAGE_VISIBILITY=public make up`.

Parameters are read from the environment or the command line:

```bash
INSTANCE_NAME=my-llm DNS_SUBDOMAIN=llm make up
SSH_ALLOWED_CIDRS='["203.0.113.0/24"]' make up   # SSH from a range instead of your current IP
ANSIBLE_TAGS=vllm ANSIBLE_ARGS=-vv make ansible-run   # re-run one role
```

Run `make help` for all targets. Main parameters:

| Variable            | Default       | Meaning                                    |
| ------------------- | ------------- | ------------------------------------------ |
| `FLAVOR`            | `nvl4-4-a16-ram32-disk80-perf2` | GPU flavor (`make gpu-flavors`); `disk0` root disks are too small |
| `IMAGE_NAME_PREFIX` | `private-llm-ubuntu-26.04` | Name prefix of the images built by `make image` |
| `IMAGE`             | `^private-llm-ubuntu-26\.04-` | Regex of the instance image name (most recent match) |
| `IMAGE_VISIBILITY`  | `private`     | `public` to deploy from a stock image |
| `BASE_IMAGE`        | `Ubuntu 26.04 LTS Resolute Raccoon` | Public image `make image` starts from |
| `IMAGE_BUILD_FLAVOR` | `a2-ram4-disk20-perf1` | CPU flavor of the `make image` build instance |
| `EXTERNAL_NETWORK`  | `ext-net1`    | Network giving instances a public IPv4 |
| `VOLUME_SIZE`       | `150`         | Persistent volume size in GB               |
| `VOLUME_TYPE`       | `CEPH_1_perf2` | Volume type (400 MB/s); empty = project default (`CEPH_1_perf1`, 200 MB/s) |
| `INSTANCE_NAME`     | `private-llm` | Instance name (also prefixes keypair and security group) |
| `DNS_ZONE`          | `igln.fr`     | OVH DNS zone                               |
| `DNS_SUBDOMAIN`     | `ia`          | A record name                              |
| `SSH_KEY`           | `~/.ssh/id_ed25519` | Private key (`.pub` is used for Terraform) |
| `SSH_ALLOWED_CIDRS` | `auto`        | JSON list of CIDRs allowed on SSH; `auto` = your current public IPv4 (`/32`) |
| `PUBLIC_IP_URL`     | `https://api.ipify.org` | Service used to detect your public IPv4 for `auto` |
| `HTTP_ALLOWED_CIDRS` | `["0.0.0.0/0"]` | JSON list of CIDRs allowed on port 80; keep it open for Let's Encrypt |
| `HTTPS_ALLOWED_CIDRS` | `["0.0.0.0/0"]` | JSON list of CIDRs allowed on port 443 (API); `auto` = your current public IPv4 (`/32`) |
| `ANSIBLE_TAGS`      | `all`         | Roles to run                               |
| `ANSIBLE_ARGS`      | `-v`          | Extra `ansible-playbook` arguments         |
| `CONFIRM`           | `no`          | Must be `yes` for `storage-destroy`        |
| `CLIENT_API`        | `all`         | Variables printed by `client-env`: `openai` (Qwen Code), `anthropic` or `all` |
| `SERVICE`           | `vllm`        | Container whose logs `make logs` follows: `vllm` or `caddy` |
| `WATCH_SECONDS`     | `10`          | Interval (seconds) between the two samples of `make metrics-watch` |

## Configuration

Model, context length and vLLM settings live in `ansible/group_vars/all/main.yml`
(`vllm_model`, `vllm_max_model_len`, `vllm_extra_args`, ...). On multi-GPU flavors the model is
split across all GPUs automatically (`vllm_tensor_parallel_size: auto`). The weights
and the N-gram table take 60 GB of GPU memory: use four L4 (96 GB), two are too small. Flags needed by coding agents
(reasoning and tool-call parsers) are pinned in `ansible/roles/vllm/vars/main.yml`.

## Security notes

- The persistent volume is a LUKS2 container. Its passphrase (`vault_llm_volume_passphrase`) only lives
  in the vault: Ansible sends it to `cryptsetup` on stdin, it is never written to the instance, and
  the volume is not unlocked at boot. Once the instance is destroyed, the volume is unreadable.
  After a reboot of the instance, run `make ansible-run` to unlock it again; until then Docker
  cannot start (its data, images included, lives on the volume, and the mount point is immutable,
  so nothing lands on the root disk). `make status` reports this state, plus GPUs, containers and
  the public endpoint.
- The API is protected by a random key (`vault_vllm_api_key`) and TLS. To also
  restrict who can reach it, set `HTTPS_ALLOWED_CIDRS` to your IPs, or to `auto` for your current one (re-run
  `make apply` when it changes). Port 80 has its own `HTTP_ALLOWED_CIDRS`: keep it open for Let's Encrypt.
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
