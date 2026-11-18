# Remote state for the dev environment (PETPLAT-3).
# Spec: docs/technical-spec.md#terraform-state-backend
#
# The bucket name includes the AWS account ID, so it is NOT hardcoded here.
# Supply it at init time (bucket is printed by scripts/bootstrap-state.sh):
#   terraform -chdir=terraform/environments/dev init -backend-config="bucket=petclinic-terraform-state-<account-id>"

terraform {
  backend "s3" {
    key            = "petclinic/dev/terraform.tfstate"
    region         = "eu-central-1"
    dynamodb_table = "petclinic-terraform-locks"
    encrypt        = true
  }
}
