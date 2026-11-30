terraform {
  required_version = ">= 1.6"

  required_providers {
    openstack = {
      source  = "terraform-provider-openstack/openstack"
      version = "~> 3.4"
    }
    ovh = {
      source  = "ovh/ovh"
      version = "~> 2.26"
    }
  }
}

# Credentials come from the OS_* and OVH_* environment variables
# (loaded from the vault-encrypted secrets/terraform.env by the Makefile).
# The region comes from OS_REGION_NAME, together with the auth URL of the same cluster.
provider "openstack" {}

provider "ovh" {}
