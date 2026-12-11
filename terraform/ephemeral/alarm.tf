resource "aws_cloudwatch_metric_alarm" "node_cpu" {
  alarm_name          = "${var.project}-node-cpu-high"
  alarm_description   = "EKS worker CPU is above the configured threshold."
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 3
  threshold           = var.alarm_threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    AutoScalingGroupName = aws_eks_node_group.workers.resources[0].autoscaling_groups[0].name
  }

  alarm_actions = [
    data.terraform_remote_state.persistent.outputs.sns_topic_arn,
  ]

  tags = {
    Name = "${var.project}-node-cpu-high"
  }
}
