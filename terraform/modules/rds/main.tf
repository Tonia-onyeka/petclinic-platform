# RDS MySQL for the three database-backed services (PETPLAT-22) and its master credentials in
# Secrets Manager (PETPLAT-23). One shared `petclinic` database serves customers, visits and vets
# (cross-service FK visits.pet_id -> pets.id).
# Spec: docs/technical-spec.md#rds-database

locals {
  name_prefix = "${var.project}-${var.environment}"

  # "8.4" or "8.4.11" -> "8.4": selects the matching parameter group family.
  engine_major_version = join(".", slice(split(".", var.engine_version), 0, 2))

  common_tags = merge(var.tags, {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  })
}

# --- Credentials ---------------------------------------------------------------------------
# The password is EPHEMERAL: it exists only in memory during plan/apply and is never written to
# state or the plan file. It is handed to RDS (password_wo) and Secrets Manager (secret_string_wo),
# both write-only attributes that are also never stored in state. Terraform cannot read the
# password back; the only copy is the Secrets Manager secret.
# RDS forbids '/', '@', '"' and space in the password, hence the explicit special set.
ephemeral "random_password" "master" {
  length           = 24
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
  min_lower        = 2
  min_upper        = 2
  min_numeric      = 2
  min_special      = 2
}

resource "aws_secretsmanager_secret" "rds_credentials" {
  name                    = "${var.project}/${var.environment}/rds-credentials"
  description             = "RDS MySQL master credentials for ${local.name_prefix} (JSON: username, password)."
  recovery_window_in_days = var.secret_recovery_window_in_days

  # Encrypted with the default AWS-managed key (aws/secretsmanager), as the spec states.
  tags = merge(local.common_tags, {
    Name = "${var.project}/${var.environment}/rds-credentials"
  })
}

resource "aws_secretsmanager_secret_version" "rds_credentials" {
  secret_id = aws_secretsmanager_secret.rds_credentials.id

  secret_string_wo = jsonencode({
    username = var.master_username
    password = ephemeral.random_password.master.result
  })
  secret_string_wo_version = var.password_version
}

# --- Networking and parameters -------------------------------------------------------------
resource "aws_db_subnet_group" "this" {
  name        = "${local.name_prefix}-mysql"
  description = "DB subnet group for ${local.name_prefix}-mysql"
  subnet_ids  = var.subnet_ids

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-mysql-subnet-group"
  })
}

resource "aws_db_parameter_group" "this" {
  name_prefix = "${local.name_prefix}-mysql-"
  family      = "mysql${local.engine_major_version}"
  description = "MySQL ${local.engine_major_version} parameters for ${local.name_prefix}: utf8mb4"

  parameter {
    name  = "character_set_server"
    value = "utf8mb4"
  }

  parameter {
    name  = "collation_server"
    value = "utf8mb4_unicode_ci"
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-mysql-params"
  })

  lifecycle {
    create_before_destroy = true
  }
}

# --- Instance ------------------------------------------------------------------------------
resource "aws_db_instance" "this" {
  identifier = "${local.name_prefix}-mysql"

  engine         = "mysql"
  engine_version = var.engine_version
  instance_class = var.instance_class

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = var.storage_type
  storage_encrypted     = true # AWS-managed default key (aws/rds)

  db_name  = var.db_name
  username = var.master_username
  port     = 3306

  password_wo         = ephemeral.random_password.master.result
  password_wo_version = var.password_version

  db_subnet_group_name   = aws_db_subnet_group.this.name
  parameter_group_name   = aws_db_parameter_group.this.name
  vpc_security_group_ids = [var.security_group_id]
  publicly_accessible    = false # subnets are public (ADR-0001); the SG and this flag keep the DB private
  multi_az               = var.multi_az

  backup_retention_period    = var.backup_retention_period
  backup_window              = "02:00-03:00"
  maintenance_window         = "sun:03:30-sun:04:30"
  copy_tags_to_snapshot      = true
  auto_minor_version_upgrade = true

  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "${local.name_prefix}-mysql-final${var.final_snapshot_suffix}"

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-mysql"
  })
}
