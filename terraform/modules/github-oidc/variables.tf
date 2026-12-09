# Input variables for the github-oidc module (PETPLAT-52).

variable "project" {
  description = "Project name, used in the role name (<project>-github-actions-role), ECR repository ARN validation and the Project tag."
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Environment name (dev or prod). Used for the Environment tag and to accept only this environment's ECR repositories."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "github_repository" {
  description = "GitHub repository whose workflows may assume the role, as <owner>/<repo> (the application repository, where build-push.yml runs). Case-sensitive: it must match the sub claim GitHub issues."
  type        = string
  default     = "Tonia-onyeka/spring-petclinic-microservices"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must be <owner>/<repo> with no wildcards or other characters."
  }
}

variable "github_branch" {
  description = "Branch whose workflow runs may assume the role. Trust is limited to pushes to this exact branch (ref:refs/heads/<branch>)."
  type        = string
  default     = "main"

  validation {
    condition     = can(regex("^[A-Za-z0-9_./-]+$", var.github_branch))
    error_message = "github_branch must be an exact branch name with no wildcards."
  }
}

variable "github_subject" {
  description = "Optional full OIDC subject that replaces the one built from github_repository and github_branch. Use it only if GitHub issues the immutable format (repo:<owner>@<owner-id>/<repo>@<repo-id>:ref:refs/heads/<branch>) for the repository. No wildcards."
  type        = string
  default     = null

  validation {
    condition     = var.github_subject == null ? true : (startswith(var.github_subject, "repo:") && !strcontains(var.github_subject, "*"))
    error_message = "github_subject must start with repo: and must not contain wildcards."
  }
}

variable "ecr_repository_arns" {
  description = "Exact ARNs of the ECR repositories the role may push to (ecr module output repository_arns). Only this environment's repositories are accepted; no wildcards."
  type        = list(string)

  validation {
    condition     = length(var.ecr_repository_arns) > 0
    error_message = "ecr_repository_arns must not be empty."
  }

  validation {
    condition = alltrue([
      for arn in var.ecr_repository_arns :
      can(regex("^arn:aws:ecr:[a-z0-9-]+:[0-9]{12}:repository/${var.project}-${var.environment}/[a-z0-9._/-]+$", arn))
    ])
    error_message = "Every entry must be a full ARN of a repository under <project>-<environment>/, without wildcards."
  }
}

variable "oidc_provider_arn" {
  description = "ARN of an existing IAM OIDC provider for https://token.actions.githubusercontent.com. Leave null to create the provider. An AWS account can hold only one provider for this URL, so set this if one already exists."
  type        = string
  default     = null

  validation {
    condition     = var.oidc_provider_arn == null ? true : can(regex("^arn:aws:iam::[0-9]{12}:oidc-provider/token\\.actions\\.githubusercontent\\.com$", var.oidc_provider_arn))
    error_message = "oidc_provider_arn must be the ARN of the token.actions.githubusercontent.com provider."
  }
}

variable "tags" {
  description = "Additional tags; Project, Environment and ManagedBy are always set."
  type        = map(string)
  default     = {}
}
