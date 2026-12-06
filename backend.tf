terraform {
  backend "s3" {
    bucket       = "amr-vprofile-eks-tfstate"
    key          = "eks/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}