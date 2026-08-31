# Org-level (cloud-scoped) credentials - authenticate confluent_service_account and
# confluent_role_binding. Create with: confluent api-key create --resource cloud
variable "cloud_api_key" {
  type      = string
  sensitive = true
  default   = null
}

variable "cloud_api_secret" {
  type      = string
  sensitive = true
  default   = null
}

# Schema Registry cluster credentials - authenticate confluent_schema.
# Delete this block (and the matching provider.tf lines) if this stage has no Schema
# Registry cluster of its own (org-wide scope only).
variable "schema_registry_id" {
  type    = string
  default = null
}

variable "schema_registry_rest_endpoint" {
  type    = string
  default = null
}

variable "schema_registry_api_key" {
  type      = string
  sensitive = true
  default   = null
}

variable "schema_registry_api_secret" {
  type      = string
  sensitive = true
  default   = null
}

# Kafka cluster credentials - authenticate confluent_kafka_topic.
# Delete this block (and the matching provider.tf lines) if this stage has no Kafka
# cluster of its own.
variable "kafka_id" {
  type    = string
  default = null
}

variable "kafka_rest_endpoint" {
  type    = string
  default = null
}

variable "kafka_api_key" {
  type      = string
  sensitive = true
  default   = null
}

variable "kafka_api_secret" {
  type      = string
  sensitive = true
  default   = null
}
