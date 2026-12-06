locals {
  # The SDLC tool: reads costs here and assumes valxel-sdlc-inventory in the workload accounts
  # (VALXEL_AWS_INVENTORY_ROLE, VALXEL_AWS_COST_EXPLORER).
  extra_pod_roles = {
    # Grafana (gitops/apps/grafana): queries each product account's app metrics with PromQL by
    # assuming valxel/valxel-<workspace>-grafana-reader there (the platform's own accounts:
    # tofu/modules/account-baseline; a customer's: agentic-sdlc's connect stack). Nothing else.
    "grafana" = {
      namespace = "grafana", service_account = "grafana", managed = []
      inline = jsonencode({ Version = "2012-10-17", Statement = [{
        Effect = "Allow", Action = ["sts:AssumeRole", "sts:TagSession"], Resource = "arn:aws:iam::*:role/valxel/valxel-*-grafana-reader"
      }] })
    }
    "sdlc-tool" = {
      namespace       = "valxel" # the chart's tool, API and workers (gitops/apps/valxel)
      service_account = "valxel"
      managed         = []
      inline = jsonencode({ Version = "2012-10-17", Statement = concat([
        { Effect = "Allow", Action = ["sts:AssumeRole", "sts:TagSession"], Resource = "arn:aws:iam::*:role/valxel-sdlc-inventory" },
        { Effect = "Allow", Action = ["ce:GetCostAndUsage", "ce:GetCostForecast"], Resource = "*" },
        # Sign the GitHub App's JWTs; the key itself never leaves KMS.
        { Effect = "Allow", Action = ["kms:Sign", "kms:GetPublicKey"], Resource = aws_kms_external_key.github_app.arn },
        ],
        # Write regulated lanes' checkpoint history to its archive, and nothing else there.
        module.checkpoint_archive.tool_statements,
        # The audit chains' heads, under Object Lock.
        module.audit_archive.tool_statements,
      ) })
    }
    # The chart's provisioner: signs the provisioning App's JWTs; the key never leaves KMS.
    "sdlc-provisioner" = {
      namespace       = "valxel"
      service_account = "valxel-provisioner"
      managed         = []
      inline = jsonencode({ Version = "2012-10-17", Statement = [
        { Effect = "Allow", Action = ["kms:Sign", "kms:GetPublicKey"], Resource = aws_kms_external_key.github_provisioner_app.arn },
      ] })
    }
  }
}
