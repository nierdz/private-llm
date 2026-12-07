# AGENTS.md

Guidance for AI coding agents working in this repository.
Human documentation lives in [README.md](README.md) and [docs/](docs/).

## Project overview

Disposable private LLM: Terraform creates a 4× NVIDIA L4 GPU instance on the Infomaniak Public
Cloud (OpenStack) and a DNS record at OVHcloud, Ansible deploys vLLM (Qwen4-35B-A3B-FP8) behind Caddy (TLS), and
any coding agent talks to it through the OpenAI- or Anthropic-compatible API. The instance is created with `make up`
and destroyed with `make down`; a separate persistent volume keeps the model weights and
TLS certificates. This setup is intentionally designed for a single user.

## Repository layout

| Path | Purpose |
| ---- | ------- |
| `Makefile` | Single entry point for every workflow (`make help`) |
| `terraform/storage/` | Persistent block volume. Rarely applied, almost never destroyed |
| `packer/` | Custom instance image (`make image`): runs `ansible/image.yml` on a CPU instance |
| `terraform/compute/` | GPU instance, keypair, security group, OVHcloud DNS A record. Created/destroyed often |
| `ansible/image.yml` | Image build: roles `common`, `docker`, `nvidia` with `image_build: true`, then identity cleanup |
| `ansible/playbook.yml` | Provisioning: roles `common`, `storage`, `docker`, `nvidia`, `vllm`, `caddy` |
| `ansible/group_vars/all/main.yml` | All tunables (model, context length, versions) |
| `ansible/vars/vault.yml` | Ansible secrets (vault-encrypted), loaded at run time by `playbook.yml` only (`include_vars`, so linting needs no password) |
| `ansible/roles/vllm/vars/main.yml` | vLLM flags required for tool calling (parsers). Do not move to group_vars |
| `scripts/bin/openstack` | OpenStack CLI wrapper decrypting `secrets/terraform.env` for each call (put in `PATH` by `.envrc`) |
| `scripts/openstack-shell.sh` | `make os-shell`: sub-shell holding only an OpenStack token, revoked on exit |
| `scripts/close-volume.sh` | Run over SSH by `make destroy`: stops Docker, unmounts and closes the LUKS volume |
| `scripts/instance-status.sh` | Run over SSH by `make status`: reports GPUs, the LUKS volume and the Docker containers |
| `scripts/client_env.py` | Prints the client environment variables (`make client-env`) and the Qwen Code settings (`make qwen-settings`) |
| `scripts/vllm_metrics.py` | Summarizes vLLM /metrics (KV cache, prefix cache, spec decode, latency) for `make metrics` and `make metrics-watch` |
| `scripts/check-vault-encrypted.sh` | pre-commit guard against clear-text secrets |
| `secrets/` | Vault-encrypted env files (only `*.example` are clear text) |
| `docs/infomaniak-setup.md` | One-off Infomaniak and OVHcloud (DNS) setup |
| `.github/workflows/ci.yml` | CI on pull requests and on `main`: lint (pre-commit, gitleaks, ansible-lint), terraform and packer validate |
| `.github/dependabot.yml` | Weekly update PRs: GitHub Actions, pip, pre-commit hooks, Terraform providers |

## Commands

```bash
make install    # venv (pyenv), pip packages, Galaxy collections, pre-commit hooks
make lint       # pre-commit on all files + ansible-lint
make tf-fmt     # terraform fmt -recursive
make help       # list every target
```

Validation that is safe to run at any time (no cloud access, no cost):

```bash
make lint
terraform -chdir=terraform/compute init -backend=false && terraform -chdir=terraform/compute validate
terraform -chdir=terraform/storage init -backend=false && terraform -chdir=terraform/storage validate
packer validate -syntax-only packer/
```

The CI (`.github/workflows/ci.yml`) runs these same checks on pull requests and on `main`. Like `make lint`, it
needs no secret: the vault password only lives in KeePassXC, so nothing in CI can decrypt
anything, and no cloud credential is required.

## Safety rules for agents

These targets cost money or destroy data. **Never run them without explicit approval from the
user in the current conversation**:

- `make up`, `make apply`: create or modify billed GPU resources.
- `make image`: creates a billed build instance, a security group and a stored image.
- `make down`, `make destroy`: destroy the instance (cheap to recreate, but interrupts the user).
- `make storage-apply`, `make storage-destroy`: the latter deletes the downloaded model weights.
- Any raw `terraform apply|destroy|import`, mutating `openstack` command or OVH API call.

A stopped instance may still be billed: the only reliable way to stop paying is to destroy it.

Ansible and SSH:

- Never run Ansible against the instance: no `make ansible-run`, `ansible-playbook` or ad-hoc `ansible`
  command. Edit the code and let the user apply it: recreating the vLLM container interrupts the
  service and reloads the model for many minutes. `make lint` (`ansible-lint`) is fine.
- Over SSH, only run read-only commands that carry no risk at all (`df -h`, `docker ps`, `docker logs`,
  `nvidia-smi`, `make status`, `make metrics`). Never write, delete, install, restart, stop or
  reconfigure anything, and no `docker exec` unless the command inside is itself read-only. If in
  doubt, do not run it: give the command to the user.
- Read-only is not enough if it prints a secret: no `docker inspect vllm`, `docker exec vllm env` or
  `/proc/*/environ`, which show the API key.

Git:

- Never commit, push or create a branch unless the user explicitly asks for it. Even then,
  ask for confirmation before running the command.

Secrets:

- Never print, decrypt to disk, or paste secrets into the conversation: no `ansible-vault view`,
  `make client-env` or `cat` of decrypted content unless the user asks for it.
- The vault password lives in KeePassXC and can only be read from an interactive terminal: agents
  cannot decrypt secrets, by design. Do not work around it (no password file, no asking the user to
  paste a password or a decrypted secret); ask the user to run the command themselves instead.
  This includes `openstack` (the `scripts/bin/openstack` wrapper) and the `os-shell`, `check-auth`,
  `instance-status` and `gpu-flavors` targets.
- If `PRIVATE_LLM_OS_SHELL` is set in your environment, you were started from `make os-shell` and hold
  an OpenStack token: tell the user, and do not use it.
- Never export the OpenStack credentials in `.envrc`: agents started from that shell would inherit them.
- Never commit `.envrc.local`, a clear-text `secrets/*` file, `*.tfstate` or `.known_hosts`.
- New secrets go in an ansible-vault encrypted file, with a clear-text `*.example` template next to it.

## Conventions

- Everything in English: code, comments, docs, commit messages.
- Pin every external version (Docker images, Terraform providers, pre-commit hooks, Galaxy
  collections). No `latest` or floating major tags.
- Every parameter is overridable from the environment through the Makefile (`VAR ?= default`),
  and passed to Terraform as `TF_VAR_*` or to Ansible as `--extra-vars`.
- Each value has a single source of truth. Example: the served model name is
  `vllm_served_model_name` in `group_vars/all/main.yml`, read by `client_env.py`; keep it a literal.
- Ansible: fully qualified module names, idempotent tasks (`changed_when` on commands), registered
  variables prefixed with the role name, `no_log: true` on tasks handling secrets.
- Formatting: `.editorconfig` (2 spaces, tabs in Makefile, 4 spaces in Python), yamllint,
  `terraform fmt`, `packer fmt`, shellcheck and shfmt (`-i 2 -ci`).

## Gotchas

- The instance boots the custom image built by `make image` (`IMAGE`/`IMAGE_VISIBILITY`):
  `image_build: true` (only in `ansible/image.yml`) skips everything needing a GPU or the volume
  (GPU check, reboot, starting Docker). After changing the NVIDIA or Docker settings, rebuild the
  image: `playbook.yml` would otherwise install the new packages on every `make up`.
- Never move `ansible/vars/vault.yml` to `group_vars`: `ansible/image.yml` runs under Packer,
  with no terminal for the KeePassXC prompt, and must not load the vault.
- `make image` boots the build instance from a Cinder volume, uploaded as a sparse qcow2 image
  (`use_blockstorage_volume`): a local-disk snapshot is a raw image of the whole disk, slow to
  copy on each boot. `image.yml` ends with `fstrim` so freed blocks are not uploaded. The image
  keeps `hw_scsi_model=virtio-scsi`, which the volume lookup by serial depends on.
- `ANTHROPIC_BASE_URL` must **not** end with `/v1` (clients append `/v1/messages`), whereas
  `OPENAI_BASE_URL` must end with `/v1`.
- The vLLM tool-call and reasoning parsers must match the model family. A wrong tool parser does
  not fail loudly: tool calls come back as raw text and agents stop working.
- `--engram-config.cpu_offload false` (`vllm_extra_args`) keeps Qwen4's 20.5 GB N-gram table on the
  GPUs. Do not remove it: the default pins the table in host RAM, and the L4 flavors stop at 32 GB.
- vLLM loads the MTP module as a second model. `ansible/roles/vllm/files/mtp_draft_dir.py` gives it a
  directory linking only to the shards it uses; `vllm_mtp_draft_dir: false` goes back to the default.
- `--trust-remote-code` runs Python code from the model repository: keep `vllm_model_revision` pinned
  to a commit, and review the `*.py` files of the repository before changing it.
- The default flavor, image regex and volume type are educated guesses until the GPU flavors are
  enabled on the project: check them with `openstack flavor list --all`, `openstack image list --public`
  and `openstack volume type list` (run by the user).
- The volume is LUKS-encrypted and opened by Ansible only (no crypttab, no key on the instance):
  never add a key file or an auto-unlock, and keep the `storage` role after `nvidia`, whose reboot
  locks the volume again. A volume holding a clear-text filesystem is refused, not reformatted.
- Docker's `data-root` is on the encrypted volume (set by the `storage` role), with the containerd
  image store disabled: Docker 29 would otherwise keep images in `/var/lib/containerd`, on the root
  disk. The `docker` role therefore only enables Docker; the `storage` role starts it.
- SSH host keys go to the project's `.known_hosts` (trust on first use with
  `StrictHostKeyChecking=accept-new`), deleted by `make destroy`: floating IPs get reused.
- Ansible finds the volume in `/dev/disk/by-id` by its serial, the volume ID. Infomaniak attaches
  volumes with virtio-scsi (`scsi-0QEMU_QEMU_HARDDISK_<full ID>`); virtio-blk would truncate it to
  20 characters (`virtio-<ID[:20]>`), so the lookup matches on the first 20 characters only.
- `make up` creates the DNS record and `make down` deletes it; resolvers may cache the missing
  record for a while after a `make down`.
- Caddy needs port 80 open to the internet for the Let's Encrypt HTTP challenge.
- Terraform state is local (gitignored). Losing it means `make down` can no longer find the
  instance: delete it from the Infomaniak Manager (instance, keypair, security group) and the OVHcloud DNS zone.
- `SSH_ALLOWED_CIDRS=auto` (default) resolves your public IPv4 at plan/apply time. If your IP
  changes, re-run `make apply` before `make ssh` or `make ansible-run`.
