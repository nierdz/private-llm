variable "volume_name" {
  description = "Name of the persistent volume. The compute stack looks it up by name."
  type        = string
  default     = "llm-data"
}

variable "volume_size_gb" {
  description = "Volume size in GB. Holds the model weights and the TLS certificates."
  type        = number
  default     = 150
}

variable "volume_type" {
  description = "Volume type (`openstack volume type list`). Empty uses the project default."
  type        = string
  default     = ""
}
