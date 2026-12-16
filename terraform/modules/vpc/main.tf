# VPC network and baseline security groups (PETPLAT-6, PETPLAT-8).
# Spec: docs/technical-spec.md#vpc-network-design, #security-groups, #terraform-modules
#
# All-public design (ADR-0001): no NAT gateway, no private subnets, no VPC endpoints.
# Security groups are the perimeter, so the SG rules below are intentionally strict.
#
# ALB security-group ownership (ADR-0012): Terraform owns the ALB SG and the ALB<->node
# rules. The Ingress must reference the ALB SG via alb.ingress.kubernetes.io/security-groups
# and leave manage-backend-security-group-rules at "false", so the AWS Load Balancer
# Controller never adds its own rules to the node SG.

locals {
  name_prefix  = "${var.project}-${var.environment}"
  cluster_name = "${var.project}-${var.environment}"

  # Mandatory tags always win over caller-supplied tags.
  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })

  # Public subnet containment in vpc_cidr. Checked here, not in a variable validation,
  # because cross-variable validation needs Terraform >= 1.9 and versions.tf allows >= 1.6.0.
  # Uses integer range comparison (no CIDR enumeration), so cost does not grow with
  # subnet size. A subnet is valid when all of these hold:
  #   1. aligned:    its address is its own network address (no host bits set)
  #   2. prefix:     its prefix length is >= the VPC prefix (not a larger block)
  #   3. in range:   its first and last addresses lie within the VPC's first and last addresses
  #
  # IPv4 dotted quad -> integer: a.b.c.d = a*2^24 + b*2^16 + c*2^8 + d
  vpc_first_int = tonumber(split(".", cidrhost(var.vpc_cidr, 0))[0]) * 16777216 + tonumber(split(".", cidrhost(var.vpc_cidr, 0))[1]) * 65536 + tonumber(split(".", cidrhost(var.vpc_cidr, 0))[2]) * 256 + tonumber(split(".", cidrhost(var.vpc_cidr, 0))[3])
  vpc_last_int  = tonumber(split(".", cidrhost(var.vpc_cidr, -1))[0]) * 16777216 + tonumber(split(".", cidrhost(var.vpc_cidr, -1))[1]) * 65536 + tonumber(split(".", cidrhost(var.vpc_cidr, -1))[2]) * 256 + tonumber(split(".", cidrhost(var.vpc_cidr, -1))[3])

  subnet_first_int = [
    for c in var.public_subnet_cidrs :
    tonumber(split(".", cidrhost(c, 0))[0]) * 16777216 + tonumber(split(".", cidrhost(c, 0))[1]) * 65536 + tonumber(split(".", cidrhost(c, 0))[2]) * 256 + tonumber(split(".", cidrhost(c, 0))[3])
  ]

  subnet_last_int = [
    for c in var.public_subnet_cidrs :
    tonumber(split(".", cidrhost(c, -1))[0]) * 16777216 + tonumber(split(".", cidrhost(c, -1))[1]) * 65536 + tonumber(split(".", cidrhost(c, -1))[2]) * 256 + tonumber(split(".", cidrhost(c, -1))[3])
  ]

  subnet_inside_vpc = [
    for i, c in var.public_subnet_cidrs :
    split("/", c)[0] == cidrhost(c, 0) &&
    tonumber(split("/", c)[1]) >= tonumber(split("/", var.vpc_cidr)[1]) &&
    local.subnet_first_int[i] >= local.vpc_first_int &&
    local.subnet_last_int[i] <= local.vpc_last_int
  ]
}

# ---------------------------------------------------------------------------
# Network
# ---------------------------------------------------------------------------

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-vpc"
  })
}

# Lock down the VPC default security group: it must not be used by any resource.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-default-sg-unused"
  })
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-igw"
  })
}

resource "aws_subnet" "public" {
  count = length(var.public_subnet_cidrs)

  vpc_id                  = aws_vpc.this.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = true

  lifecycle {
    precondition {
      condition     = local.subnet_inside_vpc[count.index]
      error_message = "public_subnet_cidrs[${count.index}] (${var.public_subnet_cidrs[count.index]}) must be an aligned block inside vpc_cidr (${var.vpc_cidr})."
    }
  }

  tags = merge(local.common_tags, {
    Name                                          = "${local.name_prefix}-public-${var.availability_zones[count.index]}"
    "kubernetes.io/cluster/${local.cluster_name}" = "shared"
    "kubernetes.io/role/elb"                      = "1"
  })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-public-rt"
  })
}

resource "aws_route_table_association" "public" {
  count = length(var.public_subnet_cidrs)

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# ---------------------------------------------------------------------------
# Security groups (spec: #security-groups)
# Rules are standalone resources so the SGs can reference each other
# (node <-> cluster, node <-> ALB) without a dependency cycle.
# ---------------------------------------------------------------------------

resource "aws_security_group" "eks_cluster" {
  name        = "${local.name_prefix}-eks-cluster-sg"
  description = "EKS control plane. Ingress 443 from EKS node SG only."
  vpc_id      = aws_vpc.this.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-cluster-sg"
  })
}

resource "aws_security_group" "eks_node" {
  name        = "${local.name_prefix}-eks-node-sg"
  description = "EKS worker nodes. Ingress from cluster SG, self, and ALB only."
  vpc_id      = aws_vpc.this.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eks-node-sg"
  })
}

resource "aws_security_group" "rds" {
  name        = "${local.name_prefix}-rds-sg"
  description = "RDS MySQL. Ingress 3306 from EKS node SG only."
  vpc_id      = aws_vpc.this.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rds-sg"
  })
}

resource "aws_security_group" "alb" {
  name        = "${local.name_prefix}-alb-sg"
  description = "Public ALB. Ingress 80/443 from internet, egress to EKS nodes only."
  vpc_id      = aws_vpc.this.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-alb-sg"
  })
}

# --- EKS cluster SG ---------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "cluster_api_from_nodes" {
  security_group_id            = aws_security_group.eks_cluster.id
  referenced_security_group_id = aws_security_group.eks_node.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  description                  = "API server access from EKS nodes"
}

resource "aws_vpc_security_group_egress_rule" "cluster_all" {
  security_group_id = aws_security_group.eks_cluster.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "Control plane egress (kubelet, webhooks, AWS APIs)"
}

# --- EKS node SG ------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "node_from_cluster" {
  security_group_id            = aws_security_group.eks_node.id
  referenced_security_group_id = aws_security_group.eks_cluster.id
  ip_protocol                  = "-1"
  description                  = "All traffic from EKS cluster SG (includes kubelet 10250)"
}

resource "aws_vpc_security_group_ingress_rule" "node_from_self" {
  security_group_id            = aws_security_group.eks_node.id
  referenced_security_group_id = aws_security_group.eks_node.id
  ip_protocol                  = "-1"
  description                  = "Inter-node and pod-to-pod communication"
}

# ALB -> pods (ALB target-type "ip", ADR-0012). Pod ENIs carry the node SG, so this one
# rule covers both traffic and health checks on the api-gateway container port. There is
# deliberately no NodePort-range rule: every Service is ClusterIP.
resource "aws_vpc_security_group_ingress_rule" "node_from_alb" {
  security_group_id            = aws_security_group.eks_node.id
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
  description                  = "ALB to pods (traffic and health checks, target-type ip)"
}

# ALB -> api-gateway management port, for the ALB health check only (PETPLAT-55 follow-up). The gateway
# serves Actuator on TCP 9091 (management.server.port), a port the Ingress and the gateway routes never
# forward to, so only the ALB health check uses this rule. Pod-to-pod traffic (Prometheus scraping 9091)
# is already covered by node_from_self. Still no NodePort range, and the source is the ALB SG, not a CIDR.
resource "aws_vpc_security_group_ingress_rule" "node_from_alb_management" {
  security_group_id            = aws_security_group.eks_node.id
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 9091
  to_port                      = 9091
  description                  = "ALB to pods, Actuator management port (health check only)"
}

resource "aws_vpc_security_group_egress_rule" "node_all" {
  security_group_id = aws_security_group.eks_node.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "Node egress (image pulls, Secrets Manager, AWS APIs)"
}

# --- RDS SG -----------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "rds_mysql_from_nodes" {
  security_group_id            = aws_security_group.rds.id
  referenced_security_group_id = aws_security_group.eks_node.id
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
  description                  = "MySQL from EKS nodes only"
}

# --- ALB SG -----------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  description       = "HTTP from internet"
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "HTTPS from internet"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_nodes" {
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = aws_security_group.eks_node.id
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
  description                  = "ALB to pods (traffic and health checks, target-type ip)"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_nodes_management" {
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = aws_security_group.eks_node.id
  ip_protocol                  = "tcp"
  from_port                    = 9091
  to_port                      = 9091
  description                  = "ALB to pods, Actuator management port (health check only)"
}
