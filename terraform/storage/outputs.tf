output "volume_id" {
  description = "ID of the persistent volume."
  value       = openstack_blockstorage_volume_v3.llm_data.id
}
