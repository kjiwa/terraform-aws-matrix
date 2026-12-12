# Filtered to "available" so a region with opted-out or impaired AZs never
# derives one that cannot launch.
data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  az = data.aws_availability_zones.available.names[0]
}

resource "aws_vpc" "this" {
  cidr_block                       = "10.20.0.0/24"
  assign_generated_ipv6_cidr_block = true
  enable_dns_support               = true
  enable_dns_hostnames             = true

  tags = {
    Name = var.name
  }
}

# One instance in one AZ, so one subnet sized to the whole VPC. /64 is the
# smallest IPv6 block AWS allocates to a subnet; cidrsubnet(..., 8, 0) carves
# the first from the VPC's amazon-provided /56.
resource "aws_subnet" "this" {
  vpc_id                          = aws_vpc.this.id
  cidr_block                      = aws_vpc.this.cidr_block
  ipv6_cidr_block                 = cidrsubnet(aws_vpc.this.ipv6_cidr_block, 8, 0)
  availability_zone               = local.az
  assign_ipv6_address_on_creation = true

  tags = {
    Name = var.name
  }
}

# IPv6-only equivalent of a NAT gateway: the instance initiates outbound IPv6
# (Cognito, the dual-stack AWS APIs) and accepts no inbound, with no hourly or
# per-GB charge. There is no IPv4 route out of this VPC.
resource "aws_egress_only_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = var.name
  }
}

# CloudFront rejects a VPC origin unless an internet gateway is attached to the
# VPC. It carries no route and no instance has a public address, so nothing is
# reachable through it; it only tells CloudFront the VPC may receive its
# traffic. Free to attach.
resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = var.name
  }
}

resource "aws_route_table" "this" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = var.name
  }
}

resource "aws_route_table_association" "this" {
  subnet_id      = aws_subnet.this.id
  route_table_id = aws_route_table.this.id
}

resource "aws_route" "ipv6_egress" {
  route_table_id              = aws_route_table.this.id
  destination_ipv6_cidr_block = "::/0"
  egress_only_gateway_id      = aws_egress_only_internet_gateway.this.id
}

# Free, and with no IPv4 path this is the only way the instance reaches S3 for
# the release artifacts and the S3-hosted dnf mirrors.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${data.aws_region.current.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.this.id]

  tags = {
    Name = "${var.name}-s3"
  }
}

resource "aws_security_group" "app" {
  name        = "${var.name}-app"
  description = "Matrix instance."
  vpc_id      = aws_vpc.this.id

  tags = {
    Name = "${var.name}-app"
  }
}

# VPC origin traffic arrives from CloudFront's public origin-facing fleet, not
# from a VPC-local address, so a same-CIDR rule silently drops it and the site
# returns 504. The managed prefix list counts against the security group's
# rule quota once per entry, so keep this to one rule.
data "aws_ec2_managed_prefix_list" "cloudfront_origin_facing" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

resource "aws_vpc_security_group_ingress_rule" "app_from_cloudfront" {
  security_group_id = aws_security_group.app.id
  description       = "tuwunel from the CloudFront origin-facing fleet (VPC origin traffic)."
  ip_protocol       = "tcp"
  from_port         = local.app_port
  to_port           = local.app_port
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront_origin_facing.id
}

resource "aws_vpc_security_group_ingress_rule" "app_ssh_from_eice" {
  security_group_id            = aws_security_group.app.id
  description                  = "SSH from the EC2 Instance Connect Endpoint."
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = aws_security_group.eice.id
}

resource "aws_vpc_security_group_egress_rule" "app_s3" {
  security_group_id = aws_security_group.app.id
  description       = "Egress to S3 over the gateway endpoint, the only IPv4 path."
  ip_protocol       = "-1"
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
}

resource "aws_vpc_security_group_egress_rule" "app_all_ipv6" {
  security_group_id = aws_security_group.app.id
  description       = "All egress IPv6: the identity provider and the dual-stack AWS API endpoints."
  ip_protocol       = "-1"
  cidr_ipv6         = "::/0"
}

# Break-glass SSH, the only out-of-band way to reach the instance: SSM's
# ec2messages has no IPv6 endpoint. Free to provision; billed only for open
# tunnel minutes.
resource "aws_ec2_instance_connect_endpoint" "this" {
  subnet_id          = aws_subnet.this.id
  security_group_ids = [aws_security_group.eice.id]
  preserve_client_ip = false

  tags = {
    Name = "${var.name}-eice"
  }
}

resource "aws_security_group" "eice" {
  name        = "${var.name}-eice"
  description = "EC2 Instance Connect Endpoint."
  vpc_id      = aws_vpc.this.id

  tags = {
    Name = "${var.name}-eice"
  }
}

resource "aws_vpc_security_group_egress_rule" "eice_ssh_to_app" {
  security_group_id            = aws_security_group.eice.id
  description                  = "SSH to the app instance."
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = aws_security_group.app.id
}
