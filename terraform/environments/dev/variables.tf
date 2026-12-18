# Input variables for the dev environment (PETPLAT-5).

variable "aws_region" {
  description = "AWS region for all resources."
  type        = string
  default     = "eu-central-1"
}

variable "environment" {
  description = "Environment name. Must be dev in this root module: the state key, cluster name, IAM names and tags all derive from it."
  type        = string
  default     = "dev"

  validation {
    condition     = var.environment == "dev"
    error_message = "environment must be dev in the dev root module (terraform/environments/dev). Use terraform/environments/prod for prod."
  }
}

variable "project" {
  description = "Project name, used in resource naming and the Project tag."
  type        = string
  default     = "petclinic"
}

# ---------------------------------------------------------------------------
# EKS (PETPLAT-15 dev, PETPLAT-17 prod)
# Spec: docs/technical-spec.md#eks-cluster, #cluster-access. The module validates these values.
# public_access_cidrs, access_entries and addon_versions.aws_ebs_csi_driver have no default: they
# are not known yet and must be supplied in the git-ignored terraform.tfvars
# (see terraform.tfvars.example).
# ---------------------------------------------------------------------------

variable "cluster_version" {
  description = "Kubernetes version of the EKS cluster (ADR-0013). Change it together with addon_versions.kube_proxy (docs/runbook.md)."
  type        = string
  default     = "1.36"
}

variable "public_access_cidrs" {
  description = "IPv4 CIDRs allowed to reach the public EKS API endpoint (ADR-0014), for example the operator's address as a /32. Required: no default."
  type        = list(string)
}

variable "access_entries" {
  description = "EKS access entries (ADR-0014): a map of short names to IAM role or user ARNs, each with an optional EKS access policy ARN (default AmazonEKSClusterAdminPolicy). At least one administrator entry is required. Required: no default."
  type = map(object({
    principal_arn = string
    policy_arn    = optional(string, "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy")
  }))
}

variable "addon_versions" {
  description = "Pinned EKS add-on versions. aws_ebs_csi_driver is required (no default); the other four default to the 1.36 versions pinned in the eks module when left unset."
  type = object({
    vpc_cni            = optional(string, "v1.23.2-eksbuild.12")
    kube_proxy         = optional(string, "v1.36.0-eksbuild.65")
    coredns            = optional(string, "v1.14.7-eksbuild.35")
    metrics_server     = optional(string, "v0.9.1-eksbuild.4")
    aws_ebs_csi_driver = string
  })
}

# ---------------------------------------------------------------------------
# DNS and Ingress (PETPLAT-28, PETPLAT-31, PETPLAT-32; ADR-0016)
# Both flags are enabled in later stages: see docs/runbook.md.
# ---------------------------------------------------------------------------

variable "domain_name" {
  description = "Dev hostname. A Route 53 zone and an ACM certificate are created for exactly this name. It must equal the host in k8s/base/ingress/ingress.yaml."
  type        = string
  default     = "petclinic-dev.tonettech.name.ng"

  validation {
    condition     = startswith(var.domain_name, "petclinic-dev.")
    error_message = "domain_name must be the dev subdomain (petclinic-dev.<parent domain>). Dev must not create a zone for the parent domain."
  }
}

variable "wait_for_certificate_validation" {
  description = "Wait for ACM to issue the certificate. Set to true only after the NS records for domain_name resolve to the Route 53 zone."
  type        = bool
  default     = false
}

variable "create_alb_record" {
  description = "Create the Route 53 alias record for the ALB. Set to true only after the Ingress has created an active ALB; set to false before deleting the Ingress."
  type        = bool
  default     = false
}

# ---------------------------------------------------------------------------
# Secrets (PETPLAT-33; ADR-0017). Values are ephemeral: pass them as TF_VAR_<name> environment
# variables, never in a tfvars file. The secrets module validates them.
# ---------------------------------------------------------------------------

variable "enable_app_secrets" {
  description = "Create the non-RDS secrets (OpenAI and optional Config Server Git). false leaves only the RDS credentials readable by External Secrets Operator; setting it to false after they exist deletes them."
  type        = bool
  default     = true
}

variable "openai_api_key_version" {
  description = "0 creates the OpenAI secret without a value. Increase by one to write openai_api_key. While above 0 the key must be supplied on every plan and apply."
  type        = number
  default     = 0
}

variable "openai_api_key" {
  description = "OpenAI API key. Never stored in state."
  type        = string
  default     = null
  sensitive   = true
  ephemeral   = true
}

variable "config_server_git_version" {
  description = "0 (default) creates no Config Server Git secrets. Increase by one to create or rewrite them."
  type        = number
  default     = 0
}

variable "config_server_git_username" {
  description = "Config Server Git username. Never stored in state."
  type        = string
  default     = null
  sensitive   = true
  ephemeral   = true
}

variable "config_server_git_password" {
  description = "Config Server Git password or access token. Never stored in state."
  type        = string
  default     = null
  sensitive   = true
  ephemeral   = true
}

# ---------------------------------------------------------------------------
# GitHub Actions OIDC (PETPLAT-52). Guide: docs/github-actions-oidc.md
# ---------------------------------------------------------------------------

variable "github_oidc_provider_arn" {
  description = "ARN of an existing GitHub Actions OIDC provider to reuse. When null, the module creates the provider."
  type        = string
  default     = null
}

variable "github_subject" {
  description = "Exact OIDC subject the GitHub Actions role trusts. When null, the module builds the traditional subject repo:<owner>/<repo>:ref:refs/heads/main, which does not match a repository that uses the immutable subject format. The application repository uses it (docs/github-actions-oidc.md section 2), so set this in the git-ignored terraform.tfvars. No wildcards: the module rejects them."
  type        = string
  default     = null
}
