# Input variables for the karpenter module (PETPLAT-73).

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

variable "region" {
  description = "AWS region of the cluster."
  type        = string
  default     = "eu-central-1"
}

variable "cluster_name" {
  description = "EKS cluster name (eks module output cluster_name)."
  type        = string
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

variable "node_role_arn" {
  description = "ARN of the IAM role for Karpenter nodes (eks module output node_role_arn)."
  type        = string

  validation {
    condition     = can(regex("^arn:[a-z-]+:iam::[0-9]{12}:role/.+$", var.node_role_arn))
    error_message = "node_role_arn must be an IAM role ARN."
  }
}

variable "node_role_name" {
  description = "Name of the IAM role for Karpenter nodes (eks module output node_role_name)."
  type        = string
}

variable "create_spot_service_linked_role" {
  description = "Create the account-wide EC2 Spot service-linked role (spot.amazonaws.com). EC2 needs it before the first Spot instance can launch, and the controller role cannot create it (PETPLAT-74). Set to true only where the role does not exist yet: an existing role makes the apply fail."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Additional tags; Project, Environment and ManagedBy are always set."
  type        = map(string)
  default     = {}
}
