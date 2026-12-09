# Outputs for the dns module (PETPLAT-28).

output "zone_id" {
  description = "Route 53 hosted zone ID."
  value       = aws_route53_zone.this.zone_id
}

output "zone_name_servers" {
  description = "Name servers of the hosted zone. Add them as NS records for the zone name at the parent domain's DNS host."
  value       = aws_route53_zone.this.name_servers
}

output "certificate_arn" {
  description = "ACM certificate ARN. The certificate is guaranteed to be issued only when wait_for_validation is true."
  value       = var.wait_for_validation ? aws_acm_certificate_validation.this[0].certificate_arn : aws_acm_certificate.this.arn
}
