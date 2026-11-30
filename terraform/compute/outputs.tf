output "instance_ip" {
  description = "Public IPv4 address of the GPU instance."
  value       = openstack_compute_instance_v2.llm.access_ip_v4
}

output "volume_id" {
  description = "ID of the persistent volume, used by Ansible to find the block device."
  value       = data.openstack_blockstorage_volume_v3.llm_data.id
}

output "fqdn" {
  description = "Public DNS name of the server."
  value       = "${var.dns_subdomain}.${var.dns_zone}"
}
