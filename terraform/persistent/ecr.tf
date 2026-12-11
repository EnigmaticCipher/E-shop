locals {
  ecr_services = toset([
    "ui",
    "catalog",
    "cart",
    "orders",
    "checkout",
  ])

  # LabRole has read-only ECR access. A repository policy grants the push
  # actions Jenkins needs without creating or editing an IAM role.
  ecr_push_actions = [
    "ecr:BatchCheckLayerAvailability",
    "ecr:CompleteLayerUpload",
    "ecr:InitiateLayerUpload",
    "ecr:PutImage",
    "ecr:UploadLayerPart",
    "ecr:BatchGetImage",
    "ecr:GetDownloadUrlForLayer",
  ]
}

resource "aws_ecr_repository" "this" {
  for_each = local.ecr_services

  name                 = "retail-${each.key}"
  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = {
    Name = "retail-${each.key}"
  }
}

resource "aws_ecr_lifecycle_policy" "this" {
  for_each = aws_ecr_repository.this

  repository = each.value.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep the last 10 images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 10
        }
        action = {
          type = "expire"
        }
      },
    ]
  })
}

resource "aws_ecr_repository_policy" "jenkins_push" {
  for_each = aws_ecr_repository.this

  repository = each.value.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowJenkinsPush"
        Effect = "Allow"
        Principal = {
          AWS = data.aws_iam_role.lab.arn
        }
        Action   = local.ecr_push_actions
        Resource = each.value.arn
      },
    ]
  })
}
