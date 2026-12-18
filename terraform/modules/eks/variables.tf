# Input variables for the eks module (PETPLAT-12).
# Spec: docs/technical-spec.md#terraform-modules (Module: eks), #eks-cluster
#
# PETPLAT-12: cluster inputs. PETPLAT-13: node group inputs (node_*). PETPLAT-14: access_entries.
# PETPLAT-84: addon_versions.

variable "project" {
  description = "Project name, used in resource naming and the Project tag."
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment name. Must be dev or prod."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be one of: dev, prod."
  }
}

variable "cluster_version" {
  description = "Kubernetes version of the EKS cluster. Default 1.36 (ADR-0013). The accepted range starts at 1.29 only because the PETPLAT-12 backlog criterion says \"1.29+\"; versions that AWS no longer supports (see ADR-0013) will be refused by the AWS API."
  type        = string
  default     = "1.36"

  validation {
    condition     = can(regex("^1\\.(29|[3-9][0-9])$", var.cluster_version))
    error_message = "cluster_version must be a Kubernetes minor version of 1.29 or later, for example \"1.36\"."
  }
}

variable "subnet_ids" {
  description = "Public subnet IDs for the cluster, in at least two availability zones (ADR-0001: all-public design)."
  type        = list(string)

  # Distinct IDs: EKS treats the list as a set, so duplicates would collapse to one subnet.
  # The module cannot check that the subnets are in two availability zones; the vpc module
  # guarantees that.
  validation {
    condition = (
      length(distinct(var.subnet_ids)) >= 2 &&
      alltrue([for s in var.subnet_ids : can(regex("^subnet-(?:[0-9a-f]{8}|[0-9a-f]{17})$", s))])
    )
    error_message = "subnet_ids must contain at least 2 distinct subnet IDs such as subnet-0123456789abcdef0."
  }
}

variable "cluster_sg_id" {
  description = "ID of the cluster security group from the vpc module (eks_cluster_sg_id). Attached as an additional cluster security group (ADR-0012)."
  type        = string

  validation {
    condition     = can(regex("^sg-(?:[0-9a-f]{8}|[0-9a-f]{17})$", var.cluster_sg_id))
    error_message = "cluster_sg_id must be a security group ID such as sg-0123456789abcdef0."
  }
}

variable "public_access_cidrs" {
  description = "IPv4 CIDRs allowed to reach the public API endpoint (ADR-0014). No default: set it in the git-ignored terraform.tfvars at deployment preparation. 0.0.0.0/0 and /0 blocks are rejected."
  type        = list(string)

  # Each entry must be a canonical IPv4 CIDR: dotted quad, prefix 1-32 written without leading
  # zeros (so /0, /00 and /000 are all rejected), and no host bits set. try() turns a cidrhost()
  # error (for example an octet above 255) into false instead of an evaluation error, because
  # HCL does not short-circuit &&.
  validation {
    condition = (
      length(var.public_access_cidrs) >= 1 &&
      alltrue([
        for c in var.public_access_cidrs :
        can(regex("^(?:[0-9]{1,3}\\.){3}[0-9]{1,3}/(?:[1-9]|[12][0-9]|3[0-2])$", c)) &&
        try(split("/", c)[0] == cidrhost(c, 0), false)
      ])
    )
    error_message = "public_access_cidrs must contain at least one canonical IPv4 CIDR (prefix 1-32, no host bits set). 0.0.0.0/0 and any /0 block are not allowed."
  }
}

variable "log_retention_days" {
  description = "Retention in days of the control-plane CloudWatch log group (dev: 7, prod: 30 per the spec). Never-expire (0) is not allowed."
  type        = number
  default     = 7

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "log_retention_days must be a retention value supported by CloudWatch Logs (1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288 or 3653)."
  }
}

# ---------------------------------------------------------------------------
# Managed node group (PETPLAT-13)
# ---------------------------------------------------------------------------

variable "node_sg_id" {
  description = "ID of the node security group from the vpc module (eks_node_sg_id). Attached to the nodes, and therefore to pod ENIs, through the launch template (ADR-0012)."
  type        = string

  validation {
    condition     = can(regex("^sg-(?:[0-9a-f]{8}|[0-9a-f]{17})$", var.node_sg_id))
    error_message = "node_sg_id must be a security group ID such as sg-0123456789abcdef0."
  }
}

variable "node_instance_types" {
  description = "Instance types for the node group. Must be Graviton (ARM64) types, because the AMI type is ARM64."
  type        = list(string)
  default     = ["t4g.small"]

  validation {
    condition = (
      length(var.node_instance_types) >= 1 &&
      alltrue([for t in var.node_instance_types : can(regex("^[a-z]+[0-9]+g[a-z]*\\.[a-z0-9]+$", t))])
    )
    error_message = "node_instance_types must contain at least one Graviton (ARM64) instance type such as t4g.small or m7g.large; x86 types cannot run the ARM64 AMI."
  }
}

variable "node_ami_type" {
  description = "AMI type for the nodes. Only AL2023_ARM_64_STANDARD is accepted (ADR-0013); the retired AL2 type is refused."
  type        = string
  default     = "AL2023_ARM_64_STANDARD"

  validation {
    condition     = var.node_ami_type == "AL2023_ARM_64_STANDARD"
    error_message = "node_ami_type must be AL2023_ARM_64_STANDARD (ADR-0013)."
  }
}

variable "node_min_size" {
  description = "Minimum number of nodes. Must not exceed node_desired_size (checked on the node group)."
  type        = number
  default     = 2

  validation {
    condition     = var.node_min_size >= 1 && floor(var.node_min_size) == var.node_min_size
    error_message = "node_min_size must be a whole number of at least 1."
  }
}

variable "node_max_size" {
  description = "Maximum number of nodes. Must not be below node_desired_size (checked on the node group)."
  type        = number
  default     = 4

  validation {
    condition     = var.node_max_size >= 1 && floor(var.node_max_size) == var.node_max_size
    error_message = "node_max_size must be a whole number of at least 1."
  }
}

variable "node_desired_size" {
  description = "Desired number of nodes. Must lie between node_min_size and node_max_size (checked on the node group)."
  type        = number
  default     = 2

  validation {
    condition     = var.node_desired_size >= 1 && floor(var.node_desired_size) == var.node_desired_size
    error_message = "node_desired_size must be a whole number of at least 1."
  }
}

variable "node_disk_size" {
  description = "Root volume size in GB (gp3, encrypted, set in the launch template). The EKS AL2023 AMI needs at least 20 GB; 100 GB is a cost guard."
  type        = number
  default     = 20

  validation {
    condition     = var.node_disk_size >= 20 && var.node_disk_size <= 100 && floor(var.node_disk_size) == var.node_disk_size
    error_message = "node_disk_size must be a whole number of GB between 20 and 100."
  }
}

variable "node_imds_hop_limit" {
  description = "IMDS hop limit on the nodes. 1 keeps pods away from the node role (ADR-0014). Raise to 2 only if the EBS CSI node plugin or another workload is verified to need it."
  type        = number
  default     = 1

  validation {
    condition     = contains([1, 2], var.node_imds_hop_limit)
    error_message = "node_imds_hop_limit must be 1 or 2."
  }
}

variable "node_labels" {
  description = "Additional Kubernetes labels for the nodes. The mandatory labels environment and managed-by always win."
  type        = map(string)
  default     = {}
}

variable "node_taints" {
  description = "Kubernetes taints for the nodes. Empty by default. An omitted value is left unset (null), not sent as an empty string."
  type = list(object({
    key    = string
    value  = optional(string)
    effect = string
  }))
  default = []

  validation {
    condition     = alltrue([for t in var.node_taints : contains(["NO_SCHEDULE", "NO_EXECUTE", "PREFER_NO_SCHEDULE"], t.effect)])
    error_message = "Each taint effect must be NO_SCHEDULE, NO_EXECUTE or PREFER_NO_SCHEDULE."
  }
}

# ---------------------------------------------------------------------------
# Cluster access (PETPLAT-14, ADR-0014)
# ---------------------------------------------------------------------------

variable "access_entries" {
  description = <<-EOT
    Explicit EKS access entries, keyed by a short name (for example "admin"). Each entry grants one
    IAM role or user (never an assumed-role session ARN) a cluster-scoped EKS access policy.
    There is deliberately no default: the administrator principal ARN is supplied by the caller
    (git-ignored terraform.tfvars), never recorded in code. The cluster is created with
    bootstrap_cluster_creator_admin_permissions = false, so at least one entry must use
    AmazonEKSClusterAdminPolicy or nobody could administer the cluster.
  EOT
  type = map(object({
    principal_arn = string
    policy_arn    = optional(string, "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy")
  }))

  validation {
    condition = anytrue([
      for k, e in var.access_entries :
      e.policy_arn == "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
    ])
    error_message = "access_entries must contain at least one administrator entry (policy_arn AmazonEKSClusterAdminPolicy, which is the default). The cluster is created without the implicit creator admin."
  }

  validation {
    condition     = alltrue([for k, e in var.access_entries : can(regex("^[a-z][a-z0-9-]{0,30}$", k))])
    error_message = "access_entries keys must be short lowercase names such as admin (letters, digits and hyphens, starting with a letter)."
  }

  # IAM role or user ARNs only. A role ARN may include a path. Assumed-role session ARNs
  # (arn:aws:sts::...) and the account root are not valid access entry principals.
  validation {
    condition = alltrue([
      for k, e in var.access_entries :
      can(regex("^arn:aws:iam::[0-9]{12}:(?:role|user)/[A-Za-z0-9+=,.@_/-]+$", e.principal_arn))
    ])
    error_message = "Each principal_arn must be the ARN of an IAM role or IAM user (arn:aws:iam::<account-id>:role/<name> or :user/<name>), not an assumed-role session ARN or the account root."
  }

  validation {
    # lower(): IAM role and user names are case-insensitive, so role/Admin and role/admin are the same principal.
    condition     = length(distinct([for k, e in var.access_entries : lower(e.principal_arn)])) == length(var.access_entries)
    error_message = "A principal can appear in only one access entry; two entries use the same principal_arn (IAM names are case-insensitive)."
  }

  validation {
    condition = alltrue([
      for k, e in var.access_entries :
      contains([
        "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy",
        "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminPolicy",
        "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy",
        "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy",
      ], e.policy_arn)
    ])
    error_message = "policy_arn must be one of AmazonEKSClusterAdminPolicy, AmazonEKSAdminPolicy, AmazonEKSEditPolicy or AmazonEKSViewPolicy (arn:aws:eks::aws:cluster-access-policy/<name>)."
  }
}

# ---------------------------------------------------------------------------
# EKS add-ons (PETPLAT-84)
# ---------------------------------------------------------------------------

variable "addon_versions" {
  description = <<-EOT
    Pinned EKS add-on versions (never "latest"). Versions are specific to the cluster Kubernetes
    version: re-resolve all of them whenever cluster_version changes (docs/runbook.md).
    Defaults are the latest versions the AWS documentation lists for Kubernetes 1.36 (checked
    2026-11-23; not yet confirmed with the EKS DescribeAddonVersions API). aws_ebs_csi_driver has
    no default because AWS does not publish its version per Kubernetes version in the documentation:
    look it up with `aws eks describe-addon-versions --addon-name aws-ebs-csi-driver --kubernetes-version <version>`.
  EOT
  type = object({
    vpc_cni            = optional(string, "v1.23.2-eksbuild.12")
    kube_proxy         = optional(string, "v1.36.0-eksbuild.65")
    coredns            = optional(string, "v1.14.7-eksbuild.35")
    metrics_server     = optional(string, "v0.9.1-eksbuild.4")
    aws_ebs_csi_driver = string
  })

  validation {
    condition = alltrue([
      for v in values(var.addon_versions) :
      can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+(?:-minimal)?-eksbuild\\.[0-9]+$", v))
    ])
    error_message = "Each add-on version must be an explicit EKS add-on version such as v1.2.3-eksbuild.4 (not latest)."
  }
}

variable "ebs_csi_controller_replicas" {
  description = "Replicas of the EBS CSI controller Deployment, set through the add-on configuration (controller.replicaCount, minimum 1). The default 2 keeps one standby for volume provisioning and attach/detach; an environment with no EBS volumes in use can set 1 to save memory."
  type        = number
  default     = 2

  validation {
    condition     = var.ebs_csi_controller_replicas >= 1 && floor(var.ebs_csi_controller_replicas) == var.ebs_csi_controller_replicas
    error_message = "ebs_csi_controller_replicas must be a whole number of at least 1."
  }
}

variable "tags" {
  description = "Additional tags merged with the mandatory Project, Environment, and ManagedBy tags."
  type        = map(string)
  default     = {}
}

variable "additional_node_group" {
  description = "Optional second managed node group, used for a blue-green change of instance type without replacing the primary group (aws_eks_node_group.this). null (the default) creates nothing. It reuses the primary group's IAM role, launch template, subnets, labels and taints."
  type = object({
    name_suffix    = string
    instance_types = list(string)
    min_size       = number
    max_size       = number
    desired_size   = number
  })
  default = null

  validation {
    condition     = var.additional_node_group == null ? true : can(regex("^[a-z0-9]([a-z0-9-]{0,28}[a-z0-9])?$", var.additional_node_group.name_suffix))
    error_message = "additional_node_group.name_suffix must be 1-30 lowercase letters, digits or hyphens, starting and ending with a letter or digit."
  }

  validation {
    condition = var.additional_node_group == null ? true : (
      length(var.additional_node_group.instance_types) >= 1 &&
      alltrue([for t in var.additional_node_group.instance_types : can(regex("^[a-z]+[0-9]+g[a-z]*\\.[a-z0-9]+$", t))])
    )
    error_message = "additional_node_group.instance_types must contain at least one Graviton (ARM64) instance type such as t4g.medium; x86 types cannot run the ARM64 AMI."
  }

  validation {
    condition = var.additional_node_group == null ? true : (
      var.additional_node_group.min_size >= 1 &&
      floor(var.additional_node_group.min_size) == var.additional_node_group.min_size &&
      floor(var.additional_node_group.max_size) == var.additional_node_group.max_size &&
      floor(var.additional_node_group.desired_size) == var.additional_node_group.desired_size &&
      var.additional_node_group.min_size <= var.additional_node_group.desired_size &&
      var.additional_node_group.desired_size <= var.additional_node_group.max_size
    )
    error_message = "additional_node_group sizes must be whole numbers with 1 <= min_size <= desired_size <= max_size."
  }
}
