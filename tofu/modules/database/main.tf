# A PostgreSQL instance for a platform service (Keycloak, the SDLC tool). Products' own databases
# come from the platform catalog through OpenChoreo and Crossplane, not from here.
#
# The master password is made and rotated by RDS in Secrets Manager (`rds!...`); External Secrets
# hands it to the service. Backups are kept for `backup_days`, with point-in-time recovery, and
# can be copied to a second region for disaster recovery.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      version               = "~> 6.0"
      configuration_aliases = [aws.dr]
    }
  }
}

resource "aws_db_parameter_group" "this" {
  name   = var.name
  family = "postgres${split(".", var.engine_version)[0]}"
  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
  parameter {
    name  = "log_min_duration_statement"
    value = "1000" # statements slower than a second, for the slow-query view
  }
  tags = var.tags
}

resource "aws_security_group" "this" {
  name        = "${var.name}-postgres"
  description = "PostgreSQL from the cluster's nodes and pods"
  vpc_id      = var.vpc_id
  # None while staging's cluster is down (the database waits, stopped, for the next run).
  dynamic "ingress" {
    for_each = length(var.client_security_group_ids) > 0 ? [1] : []
    content {
      description     = "PostgreSQL from the cluster"
      from_port       = 5432
      to_port         = 5432
      protocol        = "tcp"
      security_groups = var.client_security_group_ids
    }
  }
  tags = var.tags
}

resource "aws_db_instance" "this" {
  identifier     = var.name
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class
  db_name        = var.database

  allocated_storage     = var.storage_gb
  max_allocated_storage = var.storage_gb * 5
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = var.kms_key_arn

  username                      = "postgres_admin"
  manage_master_user_password   = true
  master_user_secret_kms_key_id = var.kms_key_arn

  db_subnet_group_name   = var.subnet_group
  vpc_security_group_ids = [aws_security_group.this.id]
  publicly_accessible    = false
  multi_az               = var.multi_az
  parameter_group_name   = aws_db_parameter_group.this.name

  backup_retention_period   = var.backup_days
  backup_window             = "07:00-08:00" # 1-2 am Central
  maintenance_window        = "sun:08:30-sun:09:30"
  copy_tags_to_snapshot     = true
  deletion_protection       = true
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.name}-final"

  auto_minor_version_upgrade            = true # patches in the maintenance window
  allow_major_version_upgrade           = false
  performance_insights_enabled          = true
  performance_insights_kms_key_id       = var.kms_key_arn
  performance_insights_retention_period = 7
  enabled_cloudwatch_logs_exports       = ["postgresql"]
  iam_database_authentication_enabled   = true

  tags = var.tags
}

# Disaster recovery: automated backups replicated to the second region, restorable there to any
# point in the retention window.
resource "aws_db_instance_automated_backups_replication" "dr" {
  count                  = var.dr_kms_key_arn == "" ? 0 : 1
  provider               = aws.dr
  source_db_instance_arn = aws_db_instance.this.arn
  kms_key_id             = var.dr_kms_key_arn
  retention_period       = var.backup_days
}

# The alarms the platform catalog's Postgres type still lacks, for the platform's own databases:
# they notify the operator's topic (alarm_actions, the heartbeats' one), not the tool: the tool
# runs on these databases.
resource "aws_cloudwatch_metric_alarm" "this" {
  for_each = {
    cpu         = { metric = "CPUUtilization", stat = "Average", above = 80, says = "CPU above 80% for 15 minutes" }
    storage     = { metric = "FreeStorageSpace", stat = "Minimum", above = -1, says = "less than 10% storage free" }
    connections = { metric = "DatabaseConnections", stat = "Maximum", above = var.max_connections_alarm, says = "connections near the limit" }
  }
  alarm_name          = "vx-${var.name}-${each.key}"
  alarm_description   = "${var.name}: ${each.value.says}"
  namespace           = "AWS/RDS"
  metric_name         = each.value.metric
  statistic           = each.value.stat
  period              = 300
  evaluation_periods  = 3
  comparison_operator = each.key == "storage" ? "LessThanThreshold" : "GreaterThanThreshold"
  threshold           = each.key == "storage" ? var.storage_gb * 1073741824 * 0.1 : each.value.above
  dimensions          = { DBInstanceIdentifier = aws_db_instance.this.identifier }
  treat_missing_data  = "notBreaching"
  alarm_actions       = var.alarm_actions
  ok_actions          = var.alarm_actions
  tags                = var.tags
}
