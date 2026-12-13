locals {
  lambda_function_name = "${var.project}-incident-handler"
}

resource "aws_sns_topic" "alerts" {
  name = "${var.project}-alerts"

  tags = {
    Name = "${var.project}-alerts"
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn = aws_sns_topic.alerts.arn

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowOwner"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action = [
          "sns:GetTopicAttributes",
          "sns:SetTopicAttributes",
          "sns:AddPermission",
          "sns:RemovePermission",
          "sns:DeleteTopic",
          "sns:Subscribe",
          "sns:ListSubscriptionsByTopic",
          "sns:Publish",
          "sns:Receive",
        ]
        Resource = aws_sns_topic.alerts.arn
      },
      {
        Sid    = "AllowCloudWatchPublish"
        Effect = "Allow"
        Principal = {
          Service = "cloudwatch.amazonaws.com"
        }
        Action   = "sns:Publish"
        Resource = aws_sns_topic.alerts.arn
        Condition = {
          StringEquals = {
            "AWS:SourceOwner" = data.aws_caller_identity.current.account_id
          }
        }
      },
    ]
  })
}

data "archive_file" "lambda" {
  type        = "zip"
  source_dir  = "${path.module}/../../lambda"
  output_path = "${path.module}/${local.lambda_function_name}.zip"

  excludes = [
    "__pycache__",
    "*.pyc",
    "tests",
    "requirements-dev.txt",
  ]
}

resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${local.lambda_function_name}"
  retention_in_days = var.lambda_log_retention_days

  tags = {
    Name = "${local.lambda_function_name}-logs"
  }
}

resource "aws_lambda_function" "incident_handler" {
  function_name = local.lambda_function_name
  role          = data.aws_iam_role.lab.arn
  runtime       = "python3.12"
  handler       = "incident_handler.handler"
  filename      = data.archive_file.lambda.output_path

  source_code_hash = data.archive_file.lambda.output_base64sha256
  timeout          = 30
  memory_size      = 128

  environment {
    variables = {
      CLUSTER   = var.cluster_name
      NODEGROUP = var.node_group_name
      TABLE     = aws_dynamodb_table.incidents.name
      BUCKET    = local.incident_bucket
      # Used in the COST ALERT record text when the billing alarm fires.
      COST_THRESHOLD_USD = tostring(var.cost_alert_threshold_usd)
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.lambda,
  ]

  tags = {
    Name = local.lambda_function_name
  }
}

resource "aws_lambda_permission" "allow_sns" {
  statement_id  = "AllowExecutionFromSNS"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.incident_handler.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alerts.arn
}

resource "aws_sns_topic_subscription" "lambda" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.incident_handler.arn

  depends_on = [
    aws_lambda_permission.allow_sns,
  ]
}
