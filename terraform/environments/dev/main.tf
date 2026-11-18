# Root module for this environment. Module wiring starts in E-2 (PETPLAT-9/10).

locals {
  # Required tags on every AWS resource (docs/technical-spec.md#required-tags).
  common_tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}
