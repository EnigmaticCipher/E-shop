# Jenkins uses LabRole, while worker nodes use the pre-created LabEksNodeRole.
# They are separate principals, so Jenkins needs an explicit mapping to the
# Kubernetes API. Worker nodes do not: EKS creates the access entry for the
# managed node group role automatically (API_AND_CONFIG_MAP mode).

resource "aws_eks_access_entry" "jenkins" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = data.aws_iam_role.jenkins.arn
  type          = "STANDARD"

  tags = {
    Name = "${var.project}-jenkins-access"
  }
}

resource "aws_eks_access_policy_association" "jenkins_admin" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = data.aws_iam_role.jenkins.arn

  policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }

  depends_on = [
    aws_eks_access_entry.jenkins,
  ]
}
