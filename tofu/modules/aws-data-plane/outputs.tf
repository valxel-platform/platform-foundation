output "plane" {
  description = "What the SDLC tool records and registers with OpenChoreo's control plane."
  value = {
    cloud    = "aws"
    name     = module.eks.cluster_name
    plane_id = var.name
    account  = local.account
    region   = local.region
    endpoint = module.eks.cluster_endpoint
    # The API's CA (public): the tool checks it when it reads the agent's CA to register the plane.
    ca_certificate = module.eks.cluster_certificate_authority_data
    vpc_id         = module.network.vpc_id
    kms_key_arn    = aws_kms_key.keys["workspace"].arn
    domain         = var.domain
    name_servers   = aws_route53_zone.plane.name_servers
  }
}

output "cluster" {
  description = "For the stack's kubernetes and helm providers."
  value = {
    name           = module.eks.cluster_name
    endpoint       = module.eks.cluster_endpoint
    ca_certificate = module.eks.cluster_certificate_authority_data
  }
}
