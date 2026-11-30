# Created on `make up`, removed on `make down`.
# If an A record with the same name already exists, delete it first or import it:
#   terraform -chdir=terraform/compute import ovh_domain_zone_record.llm <zone>/<record id>
resource "ovh_domain_zone_record" "llm" {
  zone      = var.dns_zone
  subdomain = var.dns_subdomain
  fieldtype = "A"
  ttl       = var.dns_ttl
  target    = openstack_compute_instance_v2.llm.access_ip_v4
}
