# ---------- IAM role so the EBS CSI driver can create volumes (for PVCs) ----------
module "ebs_csi_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name                      = "ebs-csi"
  attach_aws_ebs_csi_policy = true
}

# ---------- EKS cluster ----------
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = var.cluster_name        # vprofile-eks
  kubernetes_version = var.kubernetes_version  # 1.37

  # Network: from vpc.tf
  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # Let kubectl on your laptop reach the cluster
  endpoint_public_access = true

  # Give YOUR IAM user admin inside the cluster
  enable_cluster_creator_admin_permissions = true

  # Add-ons
  addons = {
    vpc-cni = {
      before_compute = true   # must exist before nodes start
    }
    eks-pod-identity-agent = {
      before_compute = true
    }
    coredns    = {}
    kube-proxy = {}
    aws-ebs-csi-driver = {
      pod_identity_association = [{
        role_arn        = module.ebs_csi_pod_identity.iam_role_arn
        service_account = "ebs-csi-controller-sa"
      }]
    }
  }

  # Worker nodes
  eks_managed_node_groups = {
    workers = {
      instance_types = ["t3.medium"]
      min_size       = 2
      max_size       = 4
      desired_size   = 3
    }
  }
}