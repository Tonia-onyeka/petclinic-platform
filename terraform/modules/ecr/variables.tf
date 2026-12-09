# Input variables for the ecr module (PETPLAT-18, PETPLAT-19).
# Spec: docs/technical-spec.md#ecr-container-registry, #module-ecr

variable "project" {
  description = "Project name, used in repository names (petclinic-{env}/{service})."
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment name (dev or prod). Repositories are created per environment under the {project}-{environment}/ namespace."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be \"dev\" or \"prod\"."
  }
}

variable "service_names" {
  description = "Service names; one ECR repository is created per name."
  type        = list(string)

  validation {
    condition     = length(var.service_names) > 0 && length(distinct(var.service_names)) == length(var.service_names)
    error_message = "service_names must be a non-empty list without duplicates."
  }

  validation {
    condition     = alltrue([for s in var.service_names : can(regex("^[a-z0-9]+(?:[._-][a-z0-9]+)*$", s))])
    error_message = "Each service name must be a valid ECR repository path segment (lowercase letters, digits, '.', '_', '-')."
  }
}

variable "image_tag_mutability" {
  description = "Tag mutability of the repositories: MUTABLE for dev (re-push the same tag), IMMUTABLE for prod (deployed tags cannot be overwritten)."
  type        = string
  default     = "MUTABLE"

  validation {
    condition     = contains(["MUTABLE", "IMMUTABLE"], var.image_tag_mutability)
    error_message = "image_tag_mutability must be MUTABLE or IMMUTABLE."
  }
}

variable "max_image_count" {
  description = "Number of newest tagged images kept per repository; older tagged images expire. Untagged images are handled by untagged_expiry_days."
  type        = number
  default     = 10

  validation {
    condition     = var.max_image_count >= 1
    error_message = "max_image_count must be at least 1."
  }
}

variable "untagged_expiry_days" {
  description = "Days after push when untagged images expire."
  type        = number
  default     = 7

  validation {
    condition     = var.untagged_expiry_days >= 1
    error_message = "untagged_expiry_days must be at least 1."
  }
}

variable "tags" {
  description = "Additional tags merged onto every repository (Project, Environment and ManagedBy are always set)."
  type        = map(string)
  default     = {}
}
