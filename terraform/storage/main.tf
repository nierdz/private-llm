# Kept in its own stack so that `make down` (which destroys the GPU instance)
# never touches the downloaded model weights.
resource "openstack_blockstorage_volume_v3" "llm_data" {
  name        = var.volume_name
  description = "Model weights and TLS certificates for the private LLM"
  size        = var.volume_size_gb
  volume_type = var.volume_type == "" ? null : var.volume_type
}
