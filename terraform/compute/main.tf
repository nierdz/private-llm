data "openstack_images_image_v2" "base" {
  name_regex  = var.image_name_regex
  visibility  = var.image_visibility
  most_recent = true
}

data "openstack_compute_flavor_v2" "gpu" {
  name = var.flavor_name
}

data "openstack_blockstorage_volume_v3" "llm_data" {
  name = var.volume_name
}

resource "openstack_compute_keypair_v2" "admin" {
  name       = "${var.instance_name}-admin"
  public_key = trimspace(file(pathexpand(var.ssh_public_key_file)))
}

resource "openstack_networking_secgroup_v2" "llm" {
  name        = "${var.instance_name}-sg"
  description = "SSH, HTTP (ACME) and HTTPS for the private LLM"
}

locals {
  ingress_rules = merge(
    { for cidr in var.ssh_allowed_cidrs : "ssh-${cidr}" => { port = 22, cidr = cidr } },
    { for cidr in var.https_allowed_cidrs : "http-${cidr}" => { port = 80, cidr = cidr } },
    { for cidr in var.https_allowed_cidrs : "https-${cidr}" => { port = 443, cidr = cidr } },
  )
}

resource "openstack_networking_secgroup_rule_v2" "ingress" {
  for_each = local.ingress_rules

  security_group_id = openstack_networking_secgroup_v2.llm.id
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = each.value.port
  port_range_max    = each.value.port
  remote_ip_prefix  = each.value.cidr
}

resource "openstack_compute_instance_v2" "llm" {
  name            = var.instance_name
  flavor_id       = data.openstack_compute_flavor_v2.gpu.id
  image_id        = data.openstack_images_image_v2.base.id
  key_pair        = openstack_compute_keypair_v2.admin.name
  security_groups = [openstack_networking_secgroup_v2.llm.name]

  network {
    name = var.external_network_name
  }
}

resource "openstack_compute_volume_attach_v2" "llm_data" {
  instance_id = openstack_compute_instance_v2.llm.id
  volume_id   = data.openstack_blockstorage_volume_v3.llm_data.id
}
