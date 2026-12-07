# Flags in SHELL, not in .SHELLFLAGS: the GNU Make 3.81 of macOS ignores .SHELLFLAGS.
SHELL := /usr/bin/env bash -eu -o pipefail
.DEFAULT_GOAL := help

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------
MAIN_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
VIRTUALENV_DIR := $(MAIN_DIR)/venv
ANSIBLE_DIR := $(MAIN_DIR)/ansible
STORAGE_DIR := $(MAIN_DIR)/terraform/storage
COMPUTE_DIR := $(MAIN_DIR)/terraform/compute
PACKER_DIR := $(MAIN_DIR)/packer
SECRETS_DIR := $(MAIN_DIR)/secrets

export PATH := $(VIRTUALENV_DIR)/bin:$(PATH)

# ---------------------------------------------------------------------------
# Parameters: every one can be set in the environment or on the command line,
# e.g.  VOLUME_SIZE=300 make storage-apply
# ---------------------------------------------------------------------------
PYTHON_VERSION ?= $(shell cat $(MAIN_DIR)/.python-version)
TERRAFORM ?= terraform
PACKER ?= packer

# The OpenStack region and auth URL come from secrets/terraform.env (OS_REGION_NAME, OS_AUTH_URL).
# 4x L4 (96 GB VRAM), 16 vCPU, 32 GB RAM, 80 GB local disk (room for the vLLM image).
FLAVOR ?= nvl4-4-a16-ram32-disk80-perf2
# Custom image built by `make image` (driver, Docker and toolkit preinstalled); the most
# recent one wins. Stock Ubuntu instead: IMAGE='^Ubuntu 26\.04 LTS' IMAGE_VISIBILITY=public
IMAGE_NAME_PREFIX ?= private-llm-ubuntu-26.04
IMAGE ?= ^$(subst .,\.,$(IMAGE_NAME_PREFIX))-
IMAGE_VISIBILITY ?= private
# `make image`: public Ubuntu image to start from, and a small CPU flavor (installing the
# prebuilt NVIDIA modules needs no GPU). The build instance boots from a volume.
BASE_IMAGE ?= Ubuntu 26.04 LTS Resolute Raccoon
IMAGE_BUILD_FLAVOR ?= a2-ram4-disk20-perf1
# Infomaniak network giving instances a public IPv4 directly.
EXTERNAL_NETWORK ?= ext-net1
VOLUME_SIZE ?= 150
# CEPH_1_perf2: 400 MB/s and 1000 IOPS, twice CEPH_1_perf1 (the project default).
# Weight loading is bound by the volume throughput. Empty: the project default.
VOLUME_TYPE ?= CEPH_1_perf2
INSTANCE_NAME ?= private-llm
DNS_ZONE ?= igln.fr
DNS_SUBDOMAIN ?= ia
SSH_KEY ?= $(HOME)/.ssh/id_ed25519
# "auto" restricts SSH to the current public IPv4 of this machine.
SSH_ALLOWED_CIDRS ?= auto
PUBLIC_IP_URL ?= https://api.ipify.org
# Port 80 only serves the Let's Encrypt challenge and redirects: it must stay open.
HTTP_ALLOWED_CIDRS ?= ["0.0.0.0/0"]
# API. "auto" restricts it to the current public IPv4 of this machine, like SSH.
HTTPS_ALLOWED_CIDRS ?= ["0.0.0.0/0"]

ANSIBLE_ARGS ?= -v
ANSIBLE_TAGS ?= all
CONFIRM ?= no
CLIENT_API ?= all
SERVICE ?= vllm
# Interval (seconds) between the two samples of `make metrics-watch`.
WATCH_SECONDS ?= 10

# The vault password is read from KeePassXC (see scripts/vault-pass-keepassxc.sh).
export ANSIBLE_VAULT_PASSWORD_FILE ?= $(MAIN_DIR)/scripts/vault-pass-keepassxc.sh
export KEEPASSXC_VAULT_ENTRY ?= private-llm-ansible-vault
export KEEPASSXC_CLI_ARGS ?=
TF_SECRETS_FILE ?= $(SECRETS_DIR)/terraform.env
ANSIBLE_VAULT_FILE ?= $(ANSIBLE_DIR)/vars/vault.yml

LLM_DOMAIN := $(DNS_SUBDOMAIN).$(DNS_ZONE)
KNOWN_HOSTS := $(MAIN_DIR)/.known_hosts

# Terraform variables (undeclared TF_VAR_* are silently ignored by Terraform).
export TF_VAR_instance_name := $(INSTANCE_NAME)
export TF_VAR_flavor_name := $(FLAVOR)
export TF_VAR_image_name_regex := $(IMAGE)
export TF_VAR_image_visibility := $(IMAGE_VISIBILITY)
export TF_VAR_external_network_name := $(EXTERNAL_NETWORK)
export TF_VAR_volume_size_gb := $(VOLUME_SIZE)
export TF_VAR_volume_type := $(VOLUME_TYPE)
export TF_VAR_dns_zone := $(DNS_ZONE)
export TF_VAR_dns_subdomain := $(DNS_SUBDOMAIN)
export TF_VAR_ssh_public_key_file := $(SSH_KEY).pub
export TF_VAR_http_allowed_cidrs := $(HTTP_ALLOWED_CIDRS)

# Load the vault-encrypted Terraform credentials into the environment. The token of
# `make os-shell` is dropped first: mixed with a password, the OpenStack client fails
# ("Token.__init__() got an unexpected keyword argument 'user_domain_name'").
LOAD_SECRETS = unset OS_AUTH_TYPE OS_TOKEN; set -a; source <(ansible-vault view $(TF_SECRETS_FILE)); set +a
# OpenStack CLI wrapper loading the same credentials on each call (see scripts/bin/openstack).
OPENSTACK := $(MAIN_DIR)/scripts/bin/openstack
# Export TF_VAR_ssh_allowed_cidrs and TF_VAR_https_allowed_cidrs, resolving auto to our public IPv4.
# Done in the recipe (not at parse time) so that only compute targets call PUBLIC_IP_URL.
CIDRS_ENV = export TF_VAR_ssh_allowed_cidrs='$(SSH_ALLOWED_CIDRS)' TF_VAR_https_allowed_cidrs='$(HTTPS_ALLOWED_CIDRS)'; \
	if [ '$(SSH_ALLOWED_CIDRS)' = auto ] || [ '$(HTTPS_ALLOWED_CIDRS)' = auto ]; then \
		public_ip="$$(curl -4 --fail --silent --show-error $(PUBLIC_IP_URL))"; \
		if [ '$(SSH_ALLOWED_CIDRS)' = auto ]; then TF_VAR_ssh_allowed_cidrs="[\"$${public_ip}/32\"]"; fi; \
		if [ '$(HTTPS_ALLOWED_CIDRS)' = auto ]; then TF_VAR_https_allowed_cidrs="[\"$${public_ip}/32\"]"; fi; \
	fi
# Run Terraform in directory $(1) with arguments $(2).
tf = $(LOAD_SECRETS); $(TERRAFORM) -chdir=$(1) $(2)
# terraform init needs no credentials: skip the KeePassXC prompt.
tf_init = $(TERRAFORM) -chdir=$(1) init
# Run Terraform in the compute stack with arguments $(1).
tf_compute = $(LOAD_SECRETS); $(CIDRS_ENV); $(TERRAFORM) -chdir=$(COMPUTE_DIR) $(1)

.PHONY: help
help: ## Show this help
	@grep -hE '^[a-zA-Z0-9_-]+:.*## ' $(MAKEFILE_LIST) | sort | \
		awk 'BEGIN {FS = ":.*## "}; {printf "\033[36m%-22s\033[0m %s\n", $$1, $$2}'

# ---------------------------------------------------------------------------
# Local tooling
# ---------------------------------------------------------------------------
# Recreated from scratch when .python-version changes.
$(VIRTUALENV_DIR)/pyvenv.cfg: $(MAIN_DIR)/.python-version
	pyenv install --skip-existing $(PYTHON_VERSION)
	rm -rf $(VIRTUALENV_DIR)
	PYENV_VERSION=$(PYTHON_VERSION) pyenv exec python -m venv $(VIRTUALENV_DIR)

.PHONY: venv
venv: $(VIRTUALENV_DIR)/pyvenv.cfg ## Create the Python virtualenv with pyenv

.PHONY: install-pip-packages
install-pip-packages: venv
	pip install --upgrade pip
	pip install --requirement $(MAIN_DIR)/requirements.txt
	@echo "Installed the OpenStack CLI: with direnv, 'openstack ...' loads secrets/terraform.env itself (scripts/bin/openstack)"

.PHONY: pre-commit-install
pre-commit-install: install-pip-packages
	pre-commit install

$(ANSIBLE_DIR)/vendor: $(ANSIBLE_DIR)/requirements.yml
	ansible-galaxy collection install --requirements-file $< --collections-path $@/collections
	touch $@

.PHONY: install
install: pre-commit-install $(ANSIBLE_DIR)/vendor ## Install everything needed locally (venv, pip, galaxy, hooks)

.PHONY: lint
lint: ## Run pre-commit hooks and ansible-lint on the whole repository
	pre-commit run --all-files
	@# The vault is only read at run time: without the password file, the linter never prompts.
	@# ANSIBLE_CONFIG: from the repository root, ansible-lint would not find the vendored collections.
	env -u ANSIBLE_VAULT_PASSWORD_FILE ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg \
		ansible-lint $(ANSIBLE_DIR)/playbook.yml $(ANSIBLE_DIR)/image.yml

.PHONY: secrets-scan
secrets-scan: ## Scan the whole git history for secrets (also run before every push)
	pre-commit run gitleaks-history --hook-stage manual

# ---------------------------------------------------------------------------
# Secrets (ansible-vault)
# ---------------------------------------------------------------------------
.PHONY: vault-pass-init
vault-pass-init: ## Generate the vault password in a new KeePassXC entry (run once)
	@: "$${KEEPASSXC_DB:?Set KEEPASSXC_DB (see .envrc.local.example)}"
	keepassxc-cli add --generate --length 48 --lower --upper --numeric $(KEEPASSXC_CLI_ARGS) \
		"$${KEEPASSXC_DB}" "$(KEEPASSXC_VAULT_ENTRY)"
	@echo "Created the KeePassXC entry '$(KEEPASSXC_VAULT_ENTRY)'"

.PHONY: vault-init
vault-init: ## Create the encrypted secret files from the examples (after vault-pass-init)
	@if [ ! -e $(TF_SECRETS_FILE) ]; then \
		ansible-vault encrypt --output $(TF_SECRETS_FILE) < $(SECRETS_DIR)/terraform.env.example; \
		echo "Created $(TF_SECRETS_FILE): fill it with 'make vault-edit FILE=secrets/terraform.env'"; \
	fi
	@if [ ! -e $(ANSIBLE_VAULT_FILE) ]; then \
		printf 'vault_vllm_api_key: %s\nvault_hf_token: ""\nvault_llm_volume_passphrase: %s\n' \
			"$$(openssl rand -hex 32)" "$$(openssl rand -hex 32)" | \
			ansible-vault encrypt --output $(ANSIBLE_VAULT_FILE); \
		echo "Created $(ANSIBLE_VAULT_FILE) with a random API key and volume passphrase"; \
	fi

.PHONY: check-auth
check-auth: ## Check the OpenStack credentials of secrets/terraform.env (prints no secret)
	@$(OPENSTACK) token issue --column expires --column project_id

.PHONY: instance-status
instance-status: ## Show the GPU instance status and the OpenStack error, if any
	@$(OPENSTACK) server show $(INSTANCE_NAME) --column status --column fault --column flavor --column addresses

.PHONY: os-shell
os-shell: ## Sub-shell where 'openstack' needs no password until its token expires
	@$(MAIN_DIR)/scripts/openstack-shell.sh

.PHONY: gpu-flavors
gpu-flavors: ## List the GPU flavors of the project (only headers until support enables GPUs)
	@$(OPENSTACK) flavor list --all --long | grep -E '^\| (ID|[^|]*\| nv)'

.PHONY: vault-edit
vault-edit: ## Edit an encrypted file: FILE=secrets/terraform.env
	ansible-vault edit $(or $(FILE),$(TF_SECRETS_FILE))

# ---------------------------------------------------------------------------
# Terraform: persistent storage (model weights volume)
# ---------------------------------------------------------------------------
.PHONY: storage-init
storage-init: ## terraform init for the storage stack
	@$(call tf_init,$(STORAGE_DIR))

.PHONY: storage-plan
storage-plan: storage-init ## Plan the persistent volume
	@$(call tf,$(STORAGE_DIR),plan)

.PHONY: storage-apply
storage-apply: storage-init ## Create the persistent volume (kept across make down)
	@$(call tf,$(STORAGE_DIR),apply)

.PHONY: storage-destroy
storage-destroy: ## Destroy the volume AND the cached model: CONFIRM=yes
	@[ "$(CONFIRM)" = "yes" ] || { echo "Refusing: re-run with CONFIRM=yes"; exit 1; }
	@$(call tf_init,$(STORAGE_DIR))
	@$(call tf,$(STORAGE_DIR),destroy)

# ---------------------------------------------------------------------------
# Terraform: GPU instance, security group, keypair and DNS record
# ---------------------------------------------------------------------------
.PHONY: init
init: ## terraform init for the compute stack
	@$(call tf_init,$(COMPUTE_DIR))

.PHONY: plan
plan: init ## Plan the GPU instance and DNS record
	@$(call tf_compute,plan)

.PHONY: apply
apply: init ## Create the GPU instance and DNS record (no provisioning)
	@$(call tf_compute,apply)

.PHONY: destroy
destroy: init ## Destroy the GPU instance and DNS record (volume is kept)
	@ip="$$($(TERRAFORM) -chdir=$(COMPUTE_DIR) output -raw instance_ip 2>/dev/null)" || ip=""; \
	if [ -n "$$ip" ]; then \
		echo "Closing the encrypted volume on $$ip..."; \
		ssh -i $(SSH_KEY) -o UserKnownHostsFile=$(KNOWN_HOSTS) -o ConnectTimeout=10 \
			ubuntu@"$$ip" 'sudo sh -s' < $(MAIN_DIR)/scripts/close-volume.sh || \
			echo "WARNING: volume not closed cleanly, destroying anyway (ext4 replays its journal on the next mount)"; \
	fi
	@$(call tf_compute,destroy)
	@rm -f $(KNOWN_HOSTS)

# ---------------------------------------------------------------------------
# Custom image (Packer)
# ---------------------------------------------------------------------------
# A temporary security group lets Packer and Ansible reach the build instance over SSH from
# this machine only; it is deleted when the build ends, failed or not. The OpenStack client
# of the venv is called directly: the credentials are already loaded in this shell.
# ansible/image.yml needs no secret: the vault password file is unset, otherwise Ansible
# would run the KeePassXC prompt, which has no terminal under Packer.
.PHONY: image
image: $(ANSIBLE_DIR)/vendor ## Build the custom image (NVIDIA driver, Docker, toolkit) with Packer
	@$(LOAD_SECRETS); \
	unset ANSIBLE_VAULT_PASSWORD_FILE; \
	os="$(VIRTUALENV_DIR)/bin/openstack"; \
	public_ip="$$(curl -4 --fail --silent --show-error $(PUBLIC_IP_URL))"; \
	network_id="$$("$$os" network show --format value --column id $(EXTERNAL_NETWORK))"; \
	sg="$(INSTANCE_NAME)-packer-$$(date +%s)"; \
	"$$os" security group create --description "Temporary: SSH to a Packer build" "$$sg" >/dev/null; \
	trap '"$$os" security group delete "$$sg" || echo "WARNING: delete security group $$sg by hand"' EXIT; \
	"$$os" security group rule create --ingress --protocol tcp --dst-port 22 \
		--remote-ip "$$public_ip/32" "$$sg" >/dev/null; \
	$(PACKER) init $(PACKER_DIR); \
	$(PACKER) build \
		-var image_name_prefix='$(IMAGE_NAME_PREFIX)' \
		-var base_image_name='$(BASE_IMAGE)' \
		-var flavor='$(IMAGE_BUILD_FLAVOR)' \
		-var network_id="$$network_id" \
		-var security_group="$$sg" \
		$(PACKER_DIR)

# ---------------------------------------------------------------------------
# Provisioning
# ---------------------------------------------------------------------------
.PHONY: ansible-run
ansible-run: $(ANSIBLE_DIR)/vendor ## Provision the instance (ANSIBLE_TAGS=vllm ANSIBLE_ARGS=-vv)
	@ip="$$($(TERRAFORM) -chdir=$(COMPUTE_DIR) output -raw instance_ip)"; \
	volume_id="$$($(TERRAFORM) -chdir=$(COMPUTE_DIR) output -raw volume_id)"; \
	cd $(ANSIBLE_DIR) && ansible-playbook playbook.yml \
		--inventory "$$ip," \
		--private-key $(SSH_KEY) \
		--ssh-common-args "-o UserKnownHostsFile=$(KNOWN_HOSTS) -o StrictHostKeyChecking=accept-new" \
		--extra-vars "llm_volume_id=$$volume_id llm_domain=$(LLM_DOMAIN)" \
		--tags $(ANSIBLE_TAGS) --diff $(ANSIBLE_ARGS)

.PHONY: up
up: apply ansible-run ## Create the instance, DNS record, and deploy the LLM
	@echo "Ready. Run 'make client-env' to get the client settings."

.PHONY: down
down: destroy ## Alias of destroy: stop paying for the GPU

# ---------------------------------------------------------------------------
# Day-to-day
# ---------------------------------------------------------------------------
.PHONY: ssh
ssh: ## SSH into the instance
	ssh -i $(SSH_KEY) -o UserKnownHostsFile=$(KNOWN_HOSTS) \
		ubuntu@"$$($(TERRAFORM) -chdir=$(COMPUTE_DIR) output -raw instance_ip)"

.PHONY: status
status: ## Report the instance state (volume, Docker, GPU) and the public endpoint
	@ip="$$($(TERRAFORM) -chdir=$(COMPUTE_DIR) output -raw instance_ip 2>/dev/null)" || ip=""; \
	if [ -z "$$ip" ]; then \
		echo "No instance IP in the Terraform state: run 'make up' (or 'make init' first)"; \
		exit 1; \
	fi; \
	echo "instance: $(INSTANCE_NAME) at $$ip"; \
	echo "endpoint: https://$(LLM_DOMAIN)"; \
	echo; \
	ssh -i $(SSH_KEY) -o UserKnownHostsFile=$(KNOWN_HOSTS) -o BatchMode=yes -o ConnectTimeout=10 \
		ubuntu@"$$ip" 'sudo sh -s' < $(MAIN_DIR)/scripts/instance-status.sh || { \
		echo "SSH failed: instance destroyed, your public IP changed (re-run 'make apply'),"; \
		echo "or host key not trusted yet (run 'make up')"; \
	}; \
	echo; \
	if curl --fail --silent --show-error --max-time 10 https://$(LLM_DOMAIN)/health >/dev/null 2>&1; then \
		echo "public  : endpoint healthy"; \
	else \
		echo "public  : endpoint NOT answering"; \
	fi

.PHONY: health
health: ## Query the public /health endpoint of the LLM server
	curl --fail --silent --show-error https://$(LLM_DOMAIN)/health && echo "healthy"

.PHONY: logs
logs: ## Follow the logs of a container (SERVICE=vllm|caddy)
	ssh -i $(SSH_KEY) -o UserKnownHostsFile=$(KNOWN_HOSTS) \
		ubuntu@"$$($(TERRAFORM) -chdir=$(COMPUTE_DIR) output -raw instance_ip)" \
		"sudo docker logs -f $(SERVICE)"

# Caddy refuses to forward /metrics, so it is read from the instance itself; the port
# comes from group_vars (single source of truth, as in scripts/client_env.py).
.PHONY: metrics
metrics: ## Show the key vLLM metrics (KV cache, prefix cache, spec decode, latency)
	ip="$$($(TERRAFORM) -chdir=$(COMPUTE_DIR) output -raw instance_ip)"; \
	port="$$(python -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["vllm_port"])' \
		$(ANSIBLE_DIR)/group_vars/all/main.yml)"; \
	ssh -i $(SSH_KEY) -o UserKnownHostsFile=$(KNOWN_HOSTS) \
		ubuntu@$$ip \
		"curl --fail --silent --show-error http://127.0.0.1:$$port/metrics" | \
		python $(MAIN_DIR)/scripts/vllm_metrics.py

# The counters of `make metrics` are cumulative since the vLLM process started: they mix the
# whole lifetime of the server. metrics-watch samples /metrics twice, WATCH_SECONDS apart, and
# reports the rates over that interval instead (prefix cache, spec decode, throughput).
.PHONY: metrics-watch
metrics-watch: ## Measure vLLM rates over an interval (WATCH_SECONDS=10)
	ip="$$($(TERRAFORM) -chdir=$(COMPUTE_DIR) output -raw instance_ip)"; \
	port="$$(python -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["vllm_port"])' \
		$(ANSIBLE_DIR)/group_vars/all/main.yml)"; \
	ssh -i $(SSH_KEY) -o UserKnownHostsFile=$(KNOWN_HOSTS) \
		ubuntu@$$ip \
		"curl --fail --silent --show-error http://127.0.0.1:$$port/metrics && printf '\n@@SAMPLE@@\n' && sleep $(WATCH_SECONDS) && curl --fail --silent --show-error http://127.0.0.1:$$port/metrics" | \
		python $(MAIN_DIR)/scripts/vllm_metrics.py --diff --interval $(WATCH_SECONDS)

.PHONY: client-env
client-env: ## Print the client environment: eval "$(make client-env)" (CLIENT_API=openai|anthropic|all)
	@ansible-vault view $(ANSIBLE_VAULT_FILE) | \
		python $(MAIN_DIR)/scripts/client_env.py --domain $(LLM_DOMAIN) \
			--vars-file $(ANSIBLE_DIR)/group_vars/all/main.yml --api $(CLIENT_API)

.PHONY: qwen-settings
qwen-settings: ## Print the Qwen Code settings: make qwen-settings > ~/.qwen/settings.json
	@python $(MAIN_DIR)/scripts/client_env.py --domain $(LLM_DOMAIN) --qwen-settings \
		--vars-file $(ANSIBLE_DIR)/group_vars/all/main.yml

.PHONY: tf-fmt
tf-fmt: ## Format all Terraform files
	$(TERRAFORM) fmt -recursive $(MAIN_DIR)/terraform
