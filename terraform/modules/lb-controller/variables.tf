# Input variables for the lb-controller module (PETPLAT-29).

variable "project" {
  description = "Project name, used in resource naming and the Project tag."
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment name (dev or prod)."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "oidc_provider_arn" {
  description = "ARN of the cluster's IAM OIDC provider (eks module output oidc_provider_arn)."
  type        = string
}

variable "oidc_provider_url" {
  description = "OIDC issuer without https:// (eks module output oidc_provider_url)."
  type        = string

  validation {
    condition     = !startswith(var.oidc_provider_url, "https://")
    error_message = "oidc_provider_url must not include https://."
  }
}

variable "tags" {
  description = "Additional tags; Project, Environment and ManagedBy are always set."
  type        = map(string)
  default     = {}
}
