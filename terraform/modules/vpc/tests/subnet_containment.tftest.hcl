# Subnet containment tests for the vpc module (PETPLAT-6).
# Requires Terraform >= 1.6.0 (native `terraform test`).
# Run from terraform/modules/vpc:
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
  environment        = "dev"
  vpc_cidr           = "10.0.0.0/16"
  availability_zones = ["eu-central-1a", "eu-central-1b"]
}

# Valid: two /24 subnets inside 10.0.0.0/16.
run "valid_slash24_subnets" {
  command = plan

  variables {
    public_subnet_cidrs = ["10.0.1.0/24", "10.0.2.0/24"]
  }

  assert {
    condition     = aws_subnet.public[0].cidr_block == "10.0.1.0/24" && aws_subnet.public[1].cidr_block == "10.0.2.0/24"
    error_message = "Expected the two /24 subnets to be planned unchanged."
  }
}

# Valid: two /27 subnets, each aligned to a /27 boundary, inside 10.0.0.0/16.
run "valid_slash27_subnets" {
  command = plan

  variables {
    public_subnet_cidrs = ["10.0.1.0/27", "10.0.1.32/27"]
  }

  assert {
    condition     = aws_subnet.public[0].cidr_block == "10.0.1.0/27" && aws_subnet.public[1].cidr_block == "10.0.1.32/27"
    error_message = "Expected the two /27 subnets to be planned unchanged."
  }
}

# Invalid: second subnet is outside the VPC range. Precondition must fail.
run "out_of_range_subnet_rejected" {
  command = plan

  variables {
    public_subnet_cidrs = ["10.0.1.0/24", "192.168.2.0/24"]
  }

  expect_failures = [
    aws_subnet.public[1],
  ]
}

# Invalid: first subnet has host bits set (10.0.1.5/24 is not the block 10.0.1.0/24). Precondition must fail.
run "unaligned_subnet_rejected" {
  command = plan

  variables {
    public_subnet_cidrs = ["10.0.1.5/24", "10.0.2.0/24"]
  }

  expect_failures = [
    aws_subnet.public[0],
  ]
}

# Invalid: a /8 block is larger than the /16 VPC. Prefix and range checks must fail.
run "larger_prefix_rejected" {
  command = plan

  variables {
    public_subnet_cidrs = ["10.0.0.0/8", "10.0.2.0/24"]
  }

  expect_failures = [
    aws_subnet.public[0],
  ]
}

# Valid boundary: the last /24 block in 10.0.0.0/16 is still inside the VPC range.
run "last_block_in_vpc_accepted" {
  command = plan

  variables {
    public_subnet_cidrs = ["10.0.254.0/24", "10.0.255.0/24"]
  }

  assert {
    condition     = aws_subnet.public[1].cidr_block == "10.0.255.0/24"
    error_message = "Expected 10.0.255.0/24 (last block in the VPC) to be accepted."
  }
}

# Invalid boundary: 10.1.0.0/24 starts just after the end of 10.0.0.0/16. Range check must fail.
run "just_past_vpc_end_rejected" {
  command = plan

  variables {
    public_subnet_cidrs = ["10.0.2.0/24", "10.1.0.0/24"]
  }

  expect_failures = [
    aws_subnet.public[1],
  ]
}
