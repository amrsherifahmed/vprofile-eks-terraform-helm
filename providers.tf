provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "vprofile-eks"
      Environment = "Dev"
      ManagedBy   = "Terraform"
    }
  }
}