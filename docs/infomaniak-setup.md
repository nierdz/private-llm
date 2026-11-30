# Provider setup

The GPU instance and its volume run on the Infomaniak Public Cloud (OpenStack). The DNS zone
`igln.fr` stays at OVHcloud, which only needs API credentials. Everything below is done once.

## 1. Infomaniak Public Cloud project and GPU access

- Create a Public Cloud project in the Infomaniak Manager.
- GPU flavors are hidden until support enables them: open a ticket asking to enable the GPU
  flavors on your project (NVIDIA L4 24 GB, `nvl4-*`; the A2 and T4 flavors are too small).
  Until then `make gpu-flavors` only prints the table headers.

## 2. OpenStack credentials

In the Manager, open the project, create (or reuse) an OpenStack user and download its
**OpenStack RC file** (`openrc`). Copy its values into `secrets/terraform.env`
(`make vault-edit FILE=secrets/terraform.env`):

| openrc variable | Note |
| --------------- | ---- |
| `OS_AUTH_URL` | Depends on the cluster of the project (`pub1`, `pub2`) |
| `OS_REGION_NAME` | Region of the same cluster (`dc3-a` for `pub1`, `dc4-a` for `pub2`) |
| `OS_PROJECT_ID` | Project ID |
| `OS_USERNAME`, `OS_PASSWORD` | OpenStack user |
| `OS_USER_DOMAIN_NAME`, `OS_PROJECT_DOMAIN_NAME` | Usually `Default` |

Do not keep the downloaded `openrc` in the repository, and never `source` it in the shell you start
an agent from: the agent would inherit the password.

Check the credentials with `make check-auth`.

## 3. OVH API credentials (DNS)

Create an application at <https://eu.api.ovh.com/createApp/>, then a consumer key at
<https://eu.api.ovh.com/createToken/> restricted to your zone:

```text
GET    /domain/zone/igln.fr/*
POST   /domain/zone/igln.fr/*
PUT    /domain/zone/igln.fr/*
DELETE /domain/zone/igln.fr/*
```

These map to `OVH_APPLICATION_KEY`, `OVH_APPLICATION_SECRET` and `OVH_CONSUMER_KEY`.

## 4. Existing A record

The Terraform DNS resource creates `ia.igln.fr` on `make up` and removes it on `make down`.
If an `ia` A record already exists, delete it in the OVHcloud control panel first, or import it:

```bash
terraform -chdir=terraform/compute import ovh_domain_zone_record.llm igln.fr/<record id>
```

## OpenStack CLI

`make install` installs the OpenStack CLI in the virtualenv. With direnv, `.envrc` puts
`scripts/bin/openstack` first in `PATH`: this wrapper decrypts `secrets/terraform.env` for each call (one
KeePassXC prompt per command), so the credentials never sit in your shell environment.

For a series of commands, `make os-shell` asks once and opens a sub-shell holding only a
Keystone token (the password stays in the vault). Infomaniak tokens last 7 days, so the token is
revoked when you `exit` the sub-shell, or close its terminal. Never start a coding agent from that sub-shell.

```bash
openstack flavor list --all | grep nv          # GPU flavors (or: make gpu-flavors)
openstack image list --public | grep -i ubuntu
openstack volume type list
openstack network list --external
```

If a default name is rejected, override it, for example
`FLAVOR=nvl4-4-a16-ram32-disk80-perf2 IMAGE='^Ubuntu 24\.04' VOLUME_TYPE=<type> make up`.
