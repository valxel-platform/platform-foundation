locals {
  # The SDLC tool: reads costs here and assumes vrixel-sdlc-inventory in the workload accounts
  # (VRIXEL_AWS_INVENTORY_ROLE, VRIXEL_AWS_COST_EXPLORER).
  extra_pod_roles = {
    "sdlc-tool" = {
      namespace       = "vrixel-sdlc"
      service_account = "vrixel-sdlc"
      managed         = []
      inline = jsonencode({ Version = "2012-10-17", Statement = [
        { Effect = "Allow", Action = ["sts:AssumeRole", "sts:TagSession"], Resource = "arn:aws:iam::*:role/vrixel-sdlc-inventory" },
        { Effect = "Allow", Action = ["ce:GetCostAndUsage", "ce:GetCostForecast"], Resource = "*" },
      ] })
    }
  }
}
