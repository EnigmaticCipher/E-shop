# FinOps guardrail: alert when estimated AWS charges cross a threshold.
#
# The AWS/Billing EstimatedCharges metric lives only in us-east-1 and updates
# roughly every 6 hours, hence period = 21600 with a Maximum statistic. It is
# the account's *estimated* charges (the lab page and Cost Explorer lag by
# hours), so treat this as an early warning, not an invoice.
#
# Flow: alarm -> SNS shopops-alerts -> Lambda incident handler, which records a
# COST ALERT incident in DynamoDB + S3. The handler must never scale nodes on
# this alarm (see lambda/incident_handler.py).
#
# Set cost_alert_threshold_usd to about 60% of the lab budget shown on the lab
# page. If the lab payer account does not publish EstimatedCharges, the alarm
# sits in INSUFFICIENT_DATA and the lab page figure remains the source of truth.

resource "aws_cloudwatch_metric_alarm" "cost_high" {
  alarm_name          = "${var.project}-cost-high"
  alarm_description   = "Estimated AWS charges above the ShopOps cost threshold. Check the lab budget; tear down the ephemeral stack if idle."
  namespace           = "AWS/Billing"
  metric_name         = "EstimatedCharges"
  statistic           = "Maximum"
  period              = 21600
  evaluation_periods  = 1
  threshold           = var.cost_alert_threshold_usd
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    Currency = "USD"
  }

  alarm_actions = [
    aws_sns_topic.alerts.arn,
  ]

  tags = {
    Name = "${var.project}-cost-high"
  }
}
