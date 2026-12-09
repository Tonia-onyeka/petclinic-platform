# Input variables for the secrets module (PETPLAT-33).
# Spec: docs/technical-spec.md#secrets-management. Decisions: ADR-0017.
#
# Secret values are sensitive AND ephemeral: `sensitive` only hides them in output, while
# `ephemeral` plus the write-only resource attribute keeps them out of state and saved plans.
# Pass them with TF_VAR_<name> environment variables, never in a tfvars file.
#
# Each *_version number controls writing. 0 (default) writes nothing. Above 0 the value must be
# supplied on every plan and apply (the provider requires it), and it is sent to AWS only when the
# number changes.

variable "project" {
  description = "Project name, used in secret names and the Project tag."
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

variable "openai_api_key_version" {
  description = "Version of the OpenAI API key value. 0 creates the secret without a value. Increase it by one to write a new value."
  type        = number
  default     = 0

  validation {
    condition     = var.openai_api_key_version >= 0 && floor(var.openai_api_key_version) == var.openai_api_key_version
    error_message = "openai_api_key_version must be a whole number, 0 or greater."
  }
}

variable "openai_api_key" {
  description = "OpenAI API key value. Required while openai_api_key_version is above 0. Never stored in state."
  type        = string
  default     = null
  sensitive   = true
  ephemeral   = true

  validation {
    # try(): trimspace(null) is an error, and || does not short-circuit before Terraform 1.12.
    condition     = var.openai_api_key_version == 0 ? true : try(length(trimspace(var.openai_api_key)) > 0, false)
    error_message = "openai_api_key must be a non-empty value while openai_api_key_version is above 0 (set TF_VAR_openai_api_key)."
  }
}

variable "config_server_git_version" {
  description = "Optional Config Server Git credentials. 0 (default) creates no Git secrets. Above 0 creates both; increase it by one to write new values. Setting it back to 0 deletes both secrets."
  type        = number
  default     = 0

  validation {
    condition     = var.config_server_git_version >= 0 && floor(var.config_server_git_version) == var.config_server_git_version
    error_message = "config_server_git_version must be a whole number, 0 or greater."
  }
}

variable "config_server_git_username" {
  description = "Config Server Git username. Required while config_server_git_version is above 0. Never stored in state."
  type        = string
  default     = null
  sensitive   = true
  ephemeral   = true

  validation {
    condition     = var.config_server_git_version == 0 ? true : try(length(trimspace(var.config_server_git_username)) > 0, false)
    error_message = "config_server_git_username must be a non-empty value while config_server_git_version is above 0."
  }
}

variable "config_server_git_password" {
  description = "Config Server Git password or access token. Required while config_server_git_version is above 0. Never stored in state."
  type        = string
  default     = null
  sensitive   = true
  ephemeral   = true

  validation {
    condition     = var.config_server_git_version == 0 ? true : try(length(trimspace(var.config_server_git_password)) > 0, false)
    error_message = "config_server_git_password must be a non-empty value while config_server_git_version is above 0."
  }
}

variable "recovery_window_in_days" {
  description = "Recovery window when a secret is deleted. 0 deletes immediately (dev: allows rebuild with the same name); 7-30 in prod."
  type        = number
  default     = 7

  validation {
    condition     = var.recovery_window_in_days == 0 || (var.recovery_window_in_days >= 7 && var.recovery_window_in_days <= 30)
    error_message = "recovery_window_in_days must be 0 or between 7 and 30."
  }
}

variable "tags" {
  description = "Additional tags; Project, Environment and ManagedBy are always set."
  type        = map(string)
  default     = {}
}
