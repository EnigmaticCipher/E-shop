resource "aws_security_group" "jenkins" {
  name        = "${var.project}-jenkins"
  description = "Jenkins webhook, UI, and SSH access for ShopOps"
  vpc_id      = aws_vpc.main.id

  dynamic "ingress" {
    for_each = setunion(toset(var.admin_cidrs), toset(var.github_hook_cidrs))

    content {
      description = "Jenkins UI and GitHub webhook delivery"
      from_port   = 8080
      to_port     = 8080
      protocol    = "tcp"
      cidr_blocks = [ingress.value]
    }
  }

  dynamic "ingress" {
    for_each = toset(var.admin_cidrs)

    content {
      description = "Jenkins SSH administration"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = [ingress.value]
    }
  }

  egress {
    description = "Outbound package installs, ECR, EKS, and GitHub"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project}-jenkins"
  }
}

resource "aws_instance" "jenkins" {
  ami                    = local.jenkins_ami_id
  instance_type          = var.jenkins_instance_type
  subnet_id              = aws_subnet.public[0].id
  vpc_security_group_ids = [aws_security_group.jenkins.id]
  iam_instance_profile   = var.jenkins_profile_name
  key_name               = var.jenkins_key_name

  user_data = templatefile("${path.module}/templates/jenkins-user-data.tftpl", {
    project     = var.project
    region      = var.region
    eks_version = var.eks_version
  })
  user_data_replace_on_change = false
  monitoring                  = false

  root_block_device {
    volume_size = var.jenkins_volume_size
    volume_type = "gp3"
    encrypted   = true
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  tags = {
    Name = "${var.project}-jenkins"
  }

  # The instance needs the default route before cloud-init starts installing
  # packages and Jenkins.
  depends_on = [
    aws_route_table_association.public,
  ]

  lifecycle {
    ignore_changes = [
      ami,
      user_data,
    ]
  }
}

resource "aws_eip" "jenkins" {
  domain = "vpc"

  tags = {
    Name = "${var.project}-jenkins"
  }
}

resource "aws_eip_association" "jenkins" {
  allocation_id = aws_eip.jenkins.id
  instance_id   = aws_instance.jenkins.id
}
