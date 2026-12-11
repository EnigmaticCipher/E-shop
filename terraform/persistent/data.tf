data "aws_caller_identity" "current" {}

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_iam_role" "lab" {
  name = var.lab_role_name
}

data "aws_ami" "jenkins" {
  most_recent = true
  owners      = ["099720109477"]

  filter {
    name   = "name"
    values = [var.jenkins_ami_name_filter]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

locals {
  azs            = slice(data.aws_availability_zones.available.names, 0, 2)
  jenkins_ami_id = var.jenkins_ami_id != "" ? var.jenkins_ami_id : data.aws_ami.jenkins.id
}
