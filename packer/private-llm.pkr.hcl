# Custom instance image: Ubuntu with the NVIDIA driver, Docker and the NVIDIA container
# toolkit already installed (ansible/image.yml), so `make up` skips their download, install
# and reboot. Built by `make image` on a small CPU flavor: installing the prebuilt kernel
# modules needs no GPU. OpenStack credentials come from the OS_* environment variables.
packer {
  required_version = ">= 1.16"
  required_plugins {
    openstack = {
      source  = "github.com/hashicorp/openstack"
      version = "= 1.1.4"
    }
    ansible = {
      source  = "github.com/hashicorp/ansible"
      version = "= 1.1.6"
    }
  }
}

variable "image_name_prefix" {
  description = "Image name prefix; a UTC timestamp is appended. Terraform picks the most recent match."
  type        = string
}

variable "base_image_name" {
  description = "Public Ubuntu image the custom image is built from (must use the 'ubuntu' login user)."
  type        = string
}

variable "flavor" {
  description = "Build flavor (CPU only). Its local disk is unused: the build instance boots from a volume."
  type        = string
}

variable "volume_size" {
  description = "Root volume size of the build instance, in GB. It becomes the image min_disk."
  type        = number
  default     = 10
}

variable "network_id" {
  description = "ID of the network giving the build instance a public IPv4 (resolved by make image)."
  type        = string
}

variable "security_group" {
  description = "Security group allowing SSH from this machine (created and deleted by make image)."
  type        = string
}

locals {
  image_name = "${var.image_name_prefix}-${formatdate("YYYYMMDD-hhmm", timestamp())}"
}

source "openstack" "private_llm" {
  source_image_filter {
    filters {
      name       = var.base_image_name
      visibility = "public"
    }
    most_recent = true
  }
  flavor          = var.flavor
  networks        = [var.network_id]
  security_groups = [var.security_group]
  ssh_username    = "ubuntu"
  ssh_ip_version  = "4"
  instance_name   = "${local.image_name}-build"

  # Boot from a Cinder volume and let Cinder upload it as a sparse qcow2 image. A snapshot of
  # a local disk is a raw image of the whole disk (20 GB for disk20), copied from Swift on
  # every boot: Terraform waited 4m17s for the instance to be created.
  use_blockstorage_volume = true
  volume_size             = var.volume_size
  image_disk_format       = "qcow2"
  # Cinder leaves min_disk at 0: refuse flavors whose root disk cannot hold the filesystem.
  image_min_disk = var.volume_size

  image_name       = local.image_name
  image_visibility = "private"
  # Same hardware properties as the base image. hw_scsi_model matters: the storage role finds
  # the volume by its full serial, which only virtio-scsi exposes (see AGENTS.md).
  metadata = {
    architecture              = "x86_64"
    hw_disk_bus               = "scsi"
    hw_scsi_model             = "virtio-scsi"
    hw_firmware_type          = "bios"
    hw_qemu_guest_agent       = "yes"
    hw_vif_multiqueue_enabled = "True"
    os_admin_user             = "ubuntu"
    os_distro                 = "ubuntu"
    os_type                   = "linux"
    os_version                = "26.04"
  }
}

build {
  sources = ["source.openstack.private_llm"]

  provisioner "ansible" {
    playbook_file = "${path.root}/../ansible/image.yml"
    user          = "ubuntu"
    # Connect straight to the instance (Packer's SSH proxy adds nothing here).
    use_proxy = false
    ansible_env_vars = [
      "ANSIBLE_CONFIG=${abspath("${path.root}/../ansible/ansible.cfg")}",
      # Throwaway build instance: its host key is not worth recording.
      "ANSIBLE_HOST_KEY_CHECKING=False",
    ]
  }
}
