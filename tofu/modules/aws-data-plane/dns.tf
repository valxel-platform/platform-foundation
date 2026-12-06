# The plane's public zone: components answer at <component>.apps.<domain>. The customer delegates it
# from their parent zone (the plane's name_servers output); cert-manager (DNS-01) and external-dns
# write here through the connect stack's role, which may change only zones tagged with the workspace.
resource "aws_route53_zone" "plane" {
  name          = var.domain
  comment       = "valxel ${var.name}: the plane's components"
  force_destroy = !local.prod
  tags          = local.tags
}
