output "cluster_name" {
  description = "EKS cluster name."
  value       = aws_eks_cluster.this.name
}

output "cluster_endpoint" {
  description = "EKS cluster API endpoint."
  value       = aws_eks_cluster.this.endpoint
}

output "cluster_certificate_authority_data" {
  description = "Base64-encoded EKS certificate authority data."
  value       = aws_eks_cluster.this.certificate_authority[0].data
}

output "kubeconfig_command" {
  description = "Command that configures kubectl for this cluster."
  value       = "aws eks update-kubeconfig --name ${aws_eks_cluster.this.name} --region ${var.region}"
}

output "node_group_name" {
  description = "EKS managed node group name."
  value       = aws_eks_node_group.workers.node_group_name
}

output "alarm_name" {
  description = "CloudWatch node CPU alarm name."
  value       = aws_cloudwatch_metric_alarm.node_cpu.alarm_name
}

output "eks_role_arn" {
  description = "IAM role used by the EKS control plane."
  value       = data.aws_iam_role.eks.arn
}

output "node_role_arn" {
  description = "IAM role used by the managed node group."
  value       = data.aws_iam_role.nodes.arn
}

output "jenkins_access_entry_arn" {
  description = "EKS access entry for the Jenkins role."
  value       = aws_eks_access_entry.jenkins.access_entry_arn
}
