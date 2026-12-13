output "vpc_id" {
  description = "VPC ID used by the ephemeral EKS stack."
  value       = aws_vpc.main.id
}

output "public_subnet_ids" {
  description = "Public subnet IDs used by the ephemeral EKS stack."
  value       = aws_subnet.public[*].id
}

output "ecr_registry" {
  description = "ECR registry hostname."
  value       = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.region}.amazonaws.com"
}

output "ecr_repository_urls" {
  description = "Map of service name to ECR repository URL."
  value = {
    for name, repo in aws_ecr_repository.this : name => repo.repository_url
  }
}

output "carts_table_name" {
  description = "DynamoDB carts table name."
  value       = aws_dynamodb_table.carts.name
}

output "incidents_table_name" {
  description = "DynamoDB incidents table name."
  value       = aws_dynamodb_table.incidents.name
}

output "incident_bucket" {
  description = "S3 bucket that stores incident JSON (created by bootstrap.sh)."
  value       = local.incident_bucket
}

output "sns_topic_arn" {
  description = "SNS topic used by the ephemeral CloudWatch alarm."
  value       = aws_sns_topic.alerts.arn
}

output "lambda_function_name" {
  description = "Incident handler Lambda function name."
  value       = aws_lambda_function.incident_handler.function_name
}

output "lambda_log_group_name" {
  description = "Incident handler CloudWatch log group name."
  value       = aws_cloudwatch_log_group.lambda.name
}

output "jenkins_instance_id" {
  description = "Jenkins EC2 instance ID."
  value       = aws_instance.jenkins.id
}

output "jenkins_public_ip" {
  description = "Stable Elastic IP of the Jenkins instance."
  value       = aws_eip.jenkins.public_ip
}

output "jenkins_url" {
  description = "Jenkins web UI URL."
  value       = "http://${aws_eip.jenkins.public_ip}:8080"
}

output "jenkins_security_group_id" {
  description = "Jenkins security group ID."
  value       = aws_security_group.jenkins.id
}

output "cluster_name" {
  description = "EKS cluster name contract value."
  value       = var.cluster_name
}

output "node_group_name" {
  description = "EKS node group name contract value."
  value       = var.node_group_name
}
