terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # State lives in the private, encrypted, versioned bucket created by
  # terraform/bootstrap. use_lockfile = native S3 locking (Terraform >= 1.10),
  # no DynamoDB table needed. The state contains generated passwords, which is
  # why that bucket is locked down (see docs/adr/0007-state-and-bootstrap.md).
  backend "s3" {
    bucket       = "ci-suanbai-baisultan-6350-tfstate"
    key          = "platform/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = var.name_prefix
      Theme       = var.theme
      ManagedBy   = "terraform"
      Environment = "final-project"
    }
  }
}
