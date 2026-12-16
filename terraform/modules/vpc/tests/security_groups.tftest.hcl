# Security-group rule tests for the vpc module (PETPLAT-8, ADR-0012).
# Run from terraform/modules/vpc:
#   terraform init -backend=false
#   terraform test
# Plan-only: the provider skips credential and account checks, so no AWS API is called.
#
# Note: terraform test cannot assert that a resource is absent. These runs pin every
# ALB/node/RDS/cluster rule to its exact port and source, so a NodePort rule cannot be
# smuggled into an existing rule. A brand-new NodePort rule resource is caught by the
# plan review (expected: 24 resources, no 30000-32767) and by the grep check in
# docs/adr/0012-alb-ip-target-type-and-sg-ownership.md.

provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

variables {
  environment         = "dev"
  vpc_cidr            = "10.0.0.0/16"
  public_subnet_cidrs = ["10.0.1.0/24", "10.0.2.0/24"]
  availability_zones  = ["eu-central-1a", "eu-central-1b"]
}

# ALB: the only 0.0.0.0/0 ingress in the module, on 80 and 443 only.
run "alb_ingress_http_https_only" {
  command = plan

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.alb_http.cidr_ipv4 == "0.0.0.0/0" &&
      aws_vpc_security_group_ingress_rule.alb_http.from_port == 80 &&
      aws_vpc_security_group_ingress_rule.alb_http.to_port == 80 &&
      aws_vpc_security_group_ingress_rule.alb_https.cidr_ipv4 == "0.0.0.0/0" &&
      aws_vpc_security_group_ingress_rule.alb_https.from_port == 443 &&
      aws_vpc_security_group_ingress_rule.alb_https.to_port == 443
    )
    error_message = "ALB SG must allow 0.0.0.0/0 on TCP 80 and 443 only."
  }
}

# ALB egress to nodes is exactly TCP 8080 (target-type ip: pod traffic and health checks).
run "alb_egress_8080_only" {
  command = plan

  assert {
    condition = (
      aws_vpc_security_group_egress_rule.alb_to_nodes.ip_protocol == "tcp" &&
      aws_vpc_security_group_egress_rule.alb_to_nodes.from_port == 8080 &&
      aws_vpc_security_group_egress_rule.alb_to_nodes.to_port == 8080 &&
      aws_vpc_security_group_egress_rule.alb_to_nodes.cidr_ipv4 == null
    )
    error_message = "ALB egress to nodes must be a single TCP 8080 rule scoped to the node SG (no NodePort range, no CIDR)."
  }
}

# Node ingress from the ALB is exactly TCP 8080, scoped to the ALB SG (not a CIDR).
run "node_ingress_from_alb_8080_only" {
  command = plan

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.node_from_alb.ip_protocol == "tcp" &&
      aws_vpc_security_group_ingress_rule.node_from_alb.from_port == 8080 &&
      aws_vpc_security_group_ingress_rule.node_from_alb.to_port == 8080 &&
      aws_vpc_security_group_ingress_rule.node_from_alb.cidr_ipv4 == null
    )
    error_message = "Node SG must allow TCP 8080 from the ALB SG only (no NodePort range, no CIDR)."
  }
}

# RDS: 3306 from the node SG only, never a CIDR.
run "rds_ingress_3306_from_nodes_only" {
  command = plan

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.rds_mysql_from_nodes.from_port == 3306 &&
      aws_vpc_security_group_ingress_rule.rds_mysql_from_nodes.to_port == 3306 &&
      aws_vpc_security_group_ingress_rule.rds_mysql_from_nodes.cidr_ipv4 == null
    )
    error_message = "RDS SG must allow TCP 3306 from the EKS node SG only."
  }
}

# EKS cluster SG: 443 from the node SG only.
run "cluster_ingress_443_from_nodes_only" {
  command = plan

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.cluster_api_from_nodes.from_port == 443 &&
      aws_vpc_security_group_ingress_rule.cluster_api_from_nodes.to_port == 443 &&
      aws_vpc_security_group_ingress_rule.cluster_api_from_nodes.cidr_ipv4 == null
    )
    error_message = "EKS cluster SG must allow TCP 443 from the EKS node SG only."
  }
}

# ALB health check of the api-gateway management port: exactly TCP 9091, between the ALB SG and the
# node SG in both directions, never a CIDR. The 8080 rules above stay exactly as they are.
run "management_port_9091_alb_only" {
  command = plan

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.node_from_alb_management.ip_protocol == "tcp" &&
      aws_vpc_security_group_ingress_rule.node_from_alb_management.from_port == 9091 &&
      aws_vpc_security_group_ingress_rule.node_from_alb_management.to_port == 9091 &&
      aws_vpc_security_group_ingress_rule.node_from_alb_management.cidr_ipv4 == null &&
      aws_vpc_security_group_egress_rule.alb_to_nodes_management.ip_protocol == "tcp" &&
      aws_vpc_security_group_egress_rule.alb_to_nodes_management.from_port == 9091 &&
      aws_vpc_security_group_egress_rule.alb_to_nodes_management.to_port == 9091 &&
      aws_vpc_security_group_egress_rule.alb_to_nodes_management.cidr_ipv4 == null
    )
    error_message = "TCP 9091 must be allowed between the ALB SG and the node SG only (no CIDR, no wider range)."
  }
}
