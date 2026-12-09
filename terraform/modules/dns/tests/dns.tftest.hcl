# Tests for the dns module (PETPLAT-28, ADR-0016).
# Run from terraform/modules/dns:
#   terraform init -backend=false
#   terraform test
# Plan-only: the provider skips credential and account checks, so no AWS API is called.

provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

variables {
  environment = "dev"
  domain_name = "petclinic-dev.example.com"
}

run "mandatory_tags_win" {
  command = plan

  variables {
    tags = { Environment = "other" }
  }

  assert {
    condition = alltrue([
      for t in [aws_route53_zone.this.tags, aws_acm_certificate.this.tags] :
      t["Project"] == "petclinic" && t["Environment"] == "dev" && t["ManagedBy"] == "terraform"
    ])
    error_message = "The zone and certificate must carry the mandatory tags."
  }
}

run "zone_and_certificate_for_the_same_name" {
  command = plan

  assert {
    condition     = aws_route53_zone.this.name == "petclinic-dev.example.com"
    error_message = "The hosted zone must be created for domain_name itself, not for its parent."
  }

  assert {
    condition = (
      aws_acm_certificate.this.domain_name == "petclinic-dev.example.com" &&
      aws_acm_certificate.this.validation_method == "DNS"
    )
    error_message = "The certificate must cover domain_name and use DNS validation."
  }

  assert {
    condition     = keys(aws_route53_record.certificate_validation) == ["petclinic-dev.example.com"]
    error_message = "A validation record must be planned for the certificate name."
  }
}

run "validation_wait_disabled_by_default" {
  command = plan

  assert {
    condition     = length(aws_acm_certificate_validation.this) == 0
    error_message = "The apply must not wait for validation unless wait_for_validation is true."
  }
}

run "validation_wait_enabled" {
  command = plan

  variables {
    wait_for_validation = true
  }

  assert {
    condition     = length(aws_acm_certificate_validation.this) == 1
    error_message = "wait_for_validation = true must create the certificate validation resource."
  }
}

run "wildcard_rejected" {
  command = plan

  variables {
    domain_name = "*.example.com"
  }

  expect_failures = [var.domain_name]
}

run "trailing_dot_rejected" {
  command = plan

  variables {
    domain_name = "petclinic-dev.example.com."
  }

  expect_failures = [var.domain_name]
}
