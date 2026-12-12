terraform {
  required_version = "~> 1.15"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.75.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "2.8.1"
    }
  }
}

provider "aws" {
  region = "ca-central-1"
}

provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}

module "matrix" {
  source = "../.."

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  host = "chat.example.com"

  oidc = {
    issuer       = "https://cognito-idp.ca-central-1.amazonaws.com/ca-central-1_example"
    client_id    = "exampleclientid"
    user_pool_id = "ca-central-1_example"
  }

  alarm_email = "alerts@example.com"
}

output "dns_records" {
  description = "Records to publish at the DNS host."
  value       = module.matrix.dns_records
}
