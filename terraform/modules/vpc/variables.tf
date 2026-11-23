# Input variables for the vpc module (PETPLAT-6).
# Spec: docs/technical-spec.md#terraform-modules (Module: vpc)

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

variable "vpc_cidr" {
  description = "VPC CIDR block (dev: 10.0.0.0/16, prod: 10.1.0.0/16)."
  type        = string

  validation {
    condition = (
      can(regex("^[0-9.]+/[0-9]+$", var.vpc_cidr)) &&
      can(cidrhost(var.vpc_cidr, 0)) &&
      tonumber(split("/", var.vpc_cidr)[1]) >= 16 &&
      tonumber(split("/", var.vpc_cidr)[1]) <= 24
    )
    error_message = "vpc_cidr must be an IPv4 CIDR with prefix length between /16 and /24."
  }
}

variable "public_subnet_cidrs" {
  description = "CIDRs for the two public subnets, one per availability zone. Each must lie inside vpc_cidr (checked in main.tf)."
  type        = list(string)

  validation {
    condition = (
      length(var.public_subnet_cidrs) == 2 &&
      length(distinct(var.public_subnet_cidrs)) == 2 &&
      alltrue([for c in var.public_subnet_cidrs : can(regex("^[0-9.]+/[0-9]+$", c)) && can(cidrhost(c, 0))])
    )
    error_message = "public_subnet_cidrs must contain exactly 2 distinct valid IPv4 CIDR blocks."
  }
}

variable "availability_zones" {
  description = "Availability zones for the public subnets, in the same order as public_subnet_cidrs."
  type        = list(string)

  validation {
    condition = (
      length(var.availability_zones) == 2 &&
      length(distinct(var.availability_zones)) == 2 &&
      alltrue([for az in var.availability_zones : can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]+[a-z]$", az))])
    )
    error_message = "availability_zones must contain exactly 2 distinct zone names (e.g. eu-central-1a, eu-central-1b)."
  }
}

variable "tags" {
  description = "Additional tags merged with the mandatory Project, Environment, and ManagedBy tags."
  type        = map(string)
  default     = {}
}
