# Input variables for the rds module (PETPLAT-22, PETPLAT-23).
# Spec: docs/technical-spec.md#module-rds

variable "project" {
  description = "Project name, used as the resource name prefix."
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment name (dev or prod)."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be \"dev\" or \"prod\"."
  }
}

variable "subnet_ids" {
  description = "Subnet IDs for the DB subnet group. At least two subnets in different AZs (RDS requirement)."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "subnet_ids must contain at least two subnets in different availability zones."
  }
}

variable "security_group_id" {
  description = "RDS security group ID (owned by the vpc module; allows 3306 from the EKS node SG only)."
  type        = string
}

variable "engine_version" {
  description = "MySQL engine version, as major.minor (for example \"8.4\", which lets RDS pick the current minor release) or a full version. The parameter group family is derived from it."
  type        = string
  default     = "8.0"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+(\\.[0-9]+)?$", var.engine_version))
    error_message = "engine_version must look like \"8.4\" or \"8.4.11\"."
  }
}

variable "instance_class" {
  description = "RDS instance class. db.t4g.micro is free-tier eligible and Graviton (ARM)."
  type        = string
  default     = "db.t4g.micro"
}

variable "allocated_storage" {
  description = "Initial storage in GB."
  type        = number
  default     = 20
}

variable "max_allocated_storage" {
  description = "Upper limit in GB for storage autoscaling. Must be greater than allocated_storage to enable autoscaling; equal (or 0) disables it."
  type        = number
  default     = 20

  validation {
    condition     = var.max_allocated_storage == 0 || var.max_allocated_storage >= var.allocated_storage
    error_message = "max_allocated_storage must be 0 (disabled) or >= allocated_storage."
  }
}

variable "storage_type" {
  description = "Storage type. gp2 per the spec; use gp3 in a real production system."
  type        = string
  default     = "gp2"
}

variable "multi_az" {
  description = "Multi-AZ deployment. false for both envs (cost); enable in a real production system for automatic failover."
  type        = bool
  default     = false
}

variable "backup_retention_period" {
  description = "Automated backup retention in days, 1 to 35. 0 (backups and point-in-time restore off) is rejected on purpose. Note: an AWS Free Plan account rejects values above its cap (7 was refused in dev), so dev uses 1."
  type        = number
  default     = 7

  validation {
    condition     = var.backup_retention_period >= 1 && var.backup_retention_period <= 35
    error_message = "backup_retention_period must be between 1 and 35 (0 would disable automated backups and point-in-time restore)."
  }
}

variable "skip_final_snapshot" {
  description = "Skip the final snapshot when the instance is deleted. true for dev, false for prod."
  type        = bool
  default     = true
}

variable "final_snapshot_suffix" {
  description = "Optional suffix for the final snapshot name, which is \"<project>-<env>-mysql-final<suffix>\". Used only when skip_final_snapshot is false. Set a unique value (for example \"-20270101\") in the same change that deletes the instance, because a snapshot with the same name must not already exist. Must be empty or hyphen-separated alphanumerics. Deliberately not generated with timestamp(), which would show a diff on every plan."
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^(-[a-zA-Z0-9]+)*$", var.final_snapshot_suffix))
    error_message = "final_snapshot_suffix must be empty or start with a hyphen followed by letters and digits, with no trailing or consecutive hyphens (for example \"-20270101\")."
  }
}

variable "deletion_protection" {
  description = "Deletion protection."
  type        = bool
  default     = false
}

variable "db_name" {
  description = "Name of the single shared database used by the customers, visits and vets services."
  type        = string
  default     = "petclinic"
}

variable "master_username" {
  description = "Master username."
  type        = string
  default     = "petclinic"
}

variable "password_version" {
  description = "Write-only password version. The master password is generated fresh on every Terraform run (ephemeral) and is sent to RDS (password_wo) and Secrets Manager (secret_string_wo) only when this value changes; both resources use this one value. HAZARD: because each run generates a different password, the two can diverge if an apply writes only one of them (the dev instance and its secret were created in separate applies and ended up with different passwords; the secret was then rewritten by bumping this value). Increment this value by one, and apply again in a single run, after ANY partially failed or interrupted apply that touched the instance or the secret, and whenever you are unsure whether both were written; a plain re-apply without a bump does not re-send the password to a side whose version already matches. Afterwards confirm that the secret works against the database. The secret version resource is replaced when this changes."
  type        = number
  default     = 1
}

variable "secret_recovery_window_in_days" {
  description = "Recovery window when the secret is deleted. 0 deletes immediately (dev: allows rebuild with the same name); 7-30 in prod."
  type        = number
  default     = 7

  validation {
    condition     = var.secret_recovery_window_in_days == 0 || (var.secret_recovery_window_in_days >= 7 && var.secret_recovery_window_in_days <= 30)
    error_message = "secret_recovery_window_in_days must be 0 or between 7 and 30."
  }
}

variable "tags" {
  description = "Additional tags merged onto every resource."
  type        = map(string)
  default     = {}
}
