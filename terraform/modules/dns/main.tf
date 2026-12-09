# Route 53 hosted zone and ACM certificate (PETPLAT-28).
# Spec: docs/technical-spec.md#dns-and-ingress. Delegation and two-stage validation: ADR-0016.
#
# The zone is created for exactly var.domain_name (dev: petclinic-dev.<parent domain>). The parent
# domain stays with its current DNS host, which delegates this name with NS records added by hand.
# The certificate covers the same name and must live in the ALB's region, which is the region of
# the provider passed to this module.

locals {
  # Mandatory tags always win over caller-supplied tags.
  tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
    Name        = var.domain_name
  })
}

resource "aws_route53_zone" "this" {
  name    = var.domain_name
  comment = "Delegated from the parent domain (ADR-0016)."

  tags = local.tags
}

resource "aws_acm_certificate" "this" {
  domain_name       = var.domain_name
  validation_method = "DNS"

  tags = local.tags

  lifecycle {
    create_before_destroy = true
  }
}

# One validation record per name on the certificate. ACM also uses these records to renew the
# certificate, so they stay in place after validation.
resource "aws_route53_record" "certificate_validation" {
  for_each = {
    for option in aws_acm_certificate.this.domain_validation_options : option.domain_name => {
      name   = option.resource_record_name
      type   = option.resource_record_type
      record = option.resource_record_value
    }
  }

  zone_id = aws_route53_zone.this.zone_id
  name    = each.value.name
  type    = each.value.type
  records = [each.value.record]
  ttl     = 60

  allow_overwrite = true
}

# Waits until ACM reports the certificate as issued. That can only happen after the parent domain
# delegates the zone, so it is off by default (stage 2 in ADR-0016).
resource "aws_acm_certificate_validation" "this" {
  count = var.wait_for_validation ? 1 : 0

  certificate_arn         = aws_acm_certificate.this.arn
  validation_record_fqdns = [for record in aws_route53_record.certificate_validation : record.fqdn]

  timeouts {
    create = "45m"
  }
}
