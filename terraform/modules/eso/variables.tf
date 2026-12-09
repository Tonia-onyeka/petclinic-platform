# Input variables for the eso module (PETPLAT-37).

variable "project" {
  description = "Project name, used in resource naming, secret paths and the Project tag."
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

variable "secret_arns" {
  description = "Exact ARNs of the Secrets Manager secrets External Secrets Operator may read. Only this environment's secrets are accepted; no wildcards."
  type        = list(string)

  validation {
    condition     = length(var.secret_arns) > 0
    error_message = "secret_arns must not be empty."
  }

  validation {
    condition = alltrue([
      for arn in var.secret_arns :
      can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:${var.project}/${var.environment}/[A-Za-z0-9/_+=.@-]+$", arn))
    ])
    error_message = "Every entry must be a full ARN of a secret under <project>/<environment>/, without wildcards."
  }
}

variable "tags" {
  description = "Additional tags; Project, Environment and ManagedBy are always set."
  type        = map(string)
  default     = {}
}
