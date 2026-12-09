# Input variables for the dns module (PETPLAT-28).
# Spec: docs/technical-spec.md#terraform-modules (Module: dns)

variable "project" {
  description = "Project name, used in the Project tag."
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment name (dev or prod), used in the Environment tag."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "domain_name" {
  description = "Fully qualified name of the hosted zone and the certificate, without a trailing dot, for example petclinic-dev.example.com."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$", var.domain_name))
    error_message = "domain_name must be a lowercase fully qualified domain name without a trailing dot or wildcard."
  }
}

variable "wait_for_validation" {
  description = "Wait until ACM has issued the certificate. Enable only after the parent domain delegates the zone to its Route 53 name servers; otherwise the apply times out."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Additional tags; Project, Environment and ManagedBy are always set."
  type        = map(string)
  default     = {}
}
