variable "region" {
  description = "AWS region. This Learner Lab project is pinned to us-east-1."
  type        = string
  default     = "us-east-1"

  validation {
    condition     = var.region == "us-east-1"
    error_message = "The ShopOps deployment is pinned to us-east-1."
  }
}

variable "project" {
  description = "Project name used as a prefix for resources and tags."
  type        = string
  default     = "shopops"

  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.project))
    error_message = "project must contain lowercase letters, numbers, and dashes only."
  }
}

variable "owner" {
  description = "Owner tag value."
  type        = string
  default     = "team"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid IPv4 CIDR range."
  }
}

variable "admin_cidrs" {
  description = "CIDR ranges allowed to reach Jenkins on ports 22 and 8080."
  type        = list(string)

  validation {
    condition = length(var.admin_cidrs) > 0 && alltrue([
      for cidr in var.admin_cidrs : can(cidrhost(cidr, 0))
    ])
    error_message = "admin_cidrs must contain at least one valid CIDR range."
  }
}

variable "github_hook_cidrs" {
  description = "GitHub webhook IPv4 ranges from https://api.github.com/meta (field hooks)."
  type        = list(string)

  validation {
    condition = length(var.github_hook_cidrs) > 0 && alltrue([
      for cidr in var.github_hook_cidrs : can(cidrhost(cidr, 0)) && can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}/[0-9]{1,2}$", cidr))
    ])
    error_message = "github_hook_cidrs must contain valid IPv4 CIDR ranges."
  }
}

variable "allow_open_admin" {
  description = "Emergency override that allows 0.0.0.0/0 in admin_cidrs. Leave false."
  type        = bool
  default     = false
}

variable "jenkins_instance_type" {
  description = "EC2 instance type for Jenkins."
  type        = string
  default     = "t3.small"

  validation {
    condition     = contains(["t3.small", "t3.medium"], var.jenkins_instance_type)
    error_message = "jenkins_instance_type must be t3.small or t3.medium."
  }
}

variable "jenkins_volume_size" {
  description = "Root EBS volume size in GiB for the Jenkins instance."
  type        = number
  default     = 20

  validation {
    condition     = var.jenkins_volume_size >= 16 && var.jenkins_volume_size <= 40
    error_message = "jenkins_volume_size must be between 16 and 40 GiB."
  }
}

variable "jenkins_profile_name" {
  description = "Pre-created LabInstanceProfile name."
  type        = string
  default     = "LabInstanceProfile"
}

variable "lab_role_name" {
  description = "Pre-created LabRole used by Jenkins and Lambda."
  type        = string
  default     = "LabRole"
}

variable "jenkins_key_name" {
  description = "EC2 key pair for Jenkins. vockey exists in the Learner Lab."
  type        = string
  default     = "vockey"
}

variable "jenkins_ami_id" {
  description = "Optional pinned Jenkins AMI ID. Leave empty to use the Ubuntu LTS lookup."
  type        = string
  default     = ""
}

variable "jenkins_ami_name_filter" {
  description = "Ubuntu LTS AMI name filter used by the Jenkins lookup."
  type        = string
  default     = "ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"
}

variable "cluster_name" {
  description = "EKS cluster name. Must match the ephemeral stack and Lambda environment."
  type        = string
  default     = "eks-shopops"

  validation {
    condition     = can(regex("^[a-zA-Z0-9-]+$", var.cluster_name))
    error_message = "cluster_name must contain letters, numbers, and dashes only."
  }
}

variable "eks_version" {
  description = "Kubernetes minor version used by EKS. Pins the kubectl client installed by Jenkins and should match the ephemeral stack."
  type        = string
  default     = "1.33"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+$", var.eks_version))
    error_message = "eks_version must look like 1.33."
  }
}

variable "node_group_name" {
  description = "EKS managed node group name. Must match the Lambda environment."
  type        = string
  default     = "shopops-workers"
}

variable "cost_alert_threshold_usd" {
  description = "Estimated-charges alarm threshold in USD. Set to about 60% of the lab budget."
  type        = number
  default     = 40

  validation {
    condition     = var.cost_alert_threshold_usd > 0
    error_message = "cost_alert_threshold_usd must be positive."
  }
}

variable "lambda_log_retention_days" {
  description = "Retention for the incident handler log group."
  type        = number
  default     = 7

  validation {
    condition     = var.lambda_log_retention_days > 0
    error_message = "lambda_log_retention_days must be positive."
  }
}

variable "incident_bucket_expiration_days" {
  description = "Expire incident JSON after this many days. Set to 0 to disable expiration."
  type        = number
  default     = 7

  validation {
    condition     = var.incident_bucket_expiration_days >= 0
    error_message = "incident_bucket_expiration_days cannot be negative."
  }
}

check "admin_cidrs_are_safe" {
  assert {
    condition     = var.allow_open_admin || !contains(var.admin_cidrs, "0.0.0.0/0")
    error_message = "admin_cidrs contains 0.0.0.0/0. Set allow_open_admin = true only for an emergency."
  }
}
