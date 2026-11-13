locals {
  # The SDLC tool: reads costs here and assumes valxel-sdlc-inventory in the workload accounts
  # (VALXEL_AWS_INVENTORY_ROLE, VALXEL_AWS_COST_EXPLORER).
  extra_pod_roles = {
    "sdlc-tool" = {
      namespace       = "valxel-sdlc"
      service_account = "valxel-sdlc"
      managed         = []
      inline = jsonencode({ Version = "2012-10-17", Statement = [
        { Effect = "Allow", Action = ["sts:AssumeRole", "sts:TagSession"], Resource = "arn:aws:iam::*:role/valxel-sdlc-inventory" },
        { Effect = "Allow", Action = ["ce:GetCostAndUsage", "ce:GetCostForecast"], Resource = "*" },
      ] })
    }
  }
}
