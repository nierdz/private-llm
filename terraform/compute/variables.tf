variable "instance_name" {
  description = "Name of the GPU instance."
  type        = string
  default     = "private-llm"
}

variable "flavor_name" {
  description = "GPU flavor (only visible once Infomaniak support has enabled GPUs): nvl4[-<GPU count>]-a<vCPU>-ram<GB>-disk<GB>-perf<n>, NVIDIA L4 24GB each; multi-GPU flavors stop at 16 vCPU and 32 GB RAM. perf1/perf2: root disk limited to 500/1000 IOPS and 200/400 MB/s. disk0 sizes the root disk to the image: too small for the driver and Docker images."
  type        = string
  default     = "nvl4-4-a16-ram32-disk80-perf2"
}

variable "image_name_regex" {
  description = "Regex matching the base image name; the most recent match wins. Must be an Ubuntu image using the 'ubuntu' login user: the custom image built by `make image`, or a stock Ubuntu image (with image_visibility = public)."
  type        = string
  default     = "^private-llm-ubuntu-26\\.04-"
}

variable "image_visibility" {
  description = "Visibility of the base image: private for the custom image built by `make image`, public for a stock Ubuntu image."
  type        = string
  default     = "private"
}

variable "volume_name" {
  description = "Name of the persistent volume created by the storage stack."
  type        = string
  default     = "llm-data"
}

variable "external_network_name" {
  description = "Infomaniak public network: the instance gets a public IPv4 directly, no floating IP needed."
  type        = string
  default     = "ext-net1"
}

variable "ssh_public_key_file" {
  description = "Path to the SSH public key authorised on the instance."
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}

variable "ssh_allowed_cidrs" {
  description = "CIDRs allowed to reach SSH. No default on purpose: the Makefile sets it to your public IP."
  type        = list(string)
}

variable "http_allowed_cidrs" {
  description = "CIDRs allowed to reach port 80. Keep it open: Let's Encrypt validates the domain from unpublished addresses, and Caddy only redirects other requests to HTTPS."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "https_allowed_cidrs" {
  description = "CIDRs allowed to reach the API on port 443."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "dns_zone" {
  description = "DNS zone hosted at OVHcloud (only the DNS stays at OVHcloud)."
  type        = string
  default     = "igln.fr"
}

variable "dns_subdomain" {
  description = "Subdomain of the A record pointing to the instance."
  type        = string
  default     = "ia"
}

variable "dns_ttl" {
  description = "TTL in seconds of the A record. Kept low because the IP changes on each deployment."
  type        = number
  default     = 60
}
