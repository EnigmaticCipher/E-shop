resource "aws_eks_addon" "vpc_cni" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "vpc-cni"

  configuration_values = jsonencode({
    env = {
      ENABLE_PREFIX_DELEGATION = "true"
      WARM_PREFIX_TARGET       = "1"
    }
  })

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  depends_on = [
    aws_eks_cluster.this,
  ]
}

# The aws-ebs-csi-driver add-on is intentionally absent. It runs as the node
# role, and the Learner Lab denies iam:AttachRolePolicy, so it could never get
# AmazonEBSCSIDriverPolicy; its controller crash-loops and every gp3 claim stays
# Pending. Persistence uses Rancher local-path instead (see
# k8s/storageclass-local-path.yaml and docs/decisions/terraform-lab-adaptations.md).
# Add the add-on here only in an account that can attach the EBS policy.

resource "aws_eks_addon" "metrics_server" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "metrics-server"

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  depends_on = [
    aws_eks_node_group.workers,
  ]
}
