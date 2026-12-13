data "terraform_remote_state" "persistent" {
  backend = "s3"

  config = {
    bucket = var.persistent_state_bucket
    key    = var.persistent_state_key
    region = var.region
  }
}

data "aws_iam_role" "eks" {
  name = var.eks_role_name
}

data "aws_iam_role" "nodes" {
  name = var.node_role_name
}

data "aws_iam_role" "jenkins" {
  name = var.jenkins_role_name
}
