# Route 53 alias record for the ALB (PETPLAT-31, ADR-0016).
#
# Terraform does not manage the ALB: the AWS Load Balancer Controller creates it from
# k8s/base/ingress/ingress.yaml. Terraform only reads it, by name, so there is no dependency
# cycle. Order: apply the Ingress, wait until the ALB is active, then set create_alb_record = true.
# While the flag is false, neither the data source nor the record exists in the plan.
#
# Set the flag back to false (and apply) BEFORE deleting the Ingress: with the ALB gone, the data
# source makes every plan fail.

locals {
  # Must equal the alb.ingress.kubernetes.io/load-balancer-name annotation of the Ingress.
  alb_name = "${var.project}-${var.environment}-alb"
}

data "aws_lb" "ingress" {
  count = var.create_alb_record ? 1 : 0

  name = local.alb_name

  lifecycle {
    postcondition {
      condition     = self.load_balancer_type == "application" && self.vpc_id == module.vpc.vpc_id
      error_message = "The load balancer ${local.alb_name} is not an application load balancer in the dev VPC."
    }
  }
}

resource "aws_route53_record" "alb_alias" {
  count = var.create_alb_record ? 1 : 0

  zone_id = module.dns.zone_id
  name    = var.domain_name
  type    = "A"

  alias {
    name                   = data.aws_lb.ingress[0].dns_name
    zone_id                = data.aws_lb.ingress[0].zone_id
    evaluate_target_health = true
  }
}
