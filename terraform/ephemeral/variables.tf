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
}

variable "owner" {
  description = "Owner tag value."
  type        = string
  default     = "team"
}

variable "persistent_state_bucket" {
  description = "S3 bucket created by scripts/bootstrap.sh."
  type        = string
}

variable "persistent_state_key" {
  description = "Key of the persistent stack state."
  type        = string
  default     = "persistent/terraform.tfstate"
}

variable "eks_version" {
  description = "EKS version selected after checking describe-cluster-versions."
  type        = string

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+$", var.eks_version))
    error_message = "eks_version must look like 1.33."
  }
}

variable "cluster_name" {
  description = "EKS cluster name. Must match the persistent contract."
  type        = string
  default     = "eks-shopops"
}

variable "node_group_name" {
  description = "EKS managed node group name. Must match the Lambda environment."
  type        = string
  default     = "shopops-workers"
}

variable "eks_role_name" {
  description = "Pre-created IAM role that EKS assumes for the control plane (trust: eks.amazonaws.com)."
  type        = string
  default     = "LabEksClusterRole"
}

variable "node_role_name" {
  description = "Pre-created IAM role that worker nodes assume (trust: ec2.amazonaws.com)."
  type        = string
  default     = "LabEksNodeRole"
}

variable "jenkins_role_name" {
  description = "Pre-created LabRole used by the Jenkins instance and access entry."
  type        = string
  default     = "LabRole"
}

variable "node_instance_type" {
  description = "EKS worker instance type."
  type        = string
  default     = "t3.medium"

  validation {
    condition     = contains(["t3.small", "t3.medium"], var.node_instance_type)
    error_message = "node_instance_type must be t3.small or t3.medium."
  }
}

variable "node_count" {
  description = "Desired number of worker nodes. Two matches the project rubric."
  type        = number
  default     = 2

  validation {
    condition     = var.node_count >= 1 && var.node_count <= 3
    error_message = "node_count must be between 1 and 3."
  }
}

variable "node_min_size" {
  description = "Minimum node group size."
  type        = number
  default     = 2

  validation {
    condition     = var.node_min_size >= 1 && var.node_min_size <= 3
    error_message = "node_min_size must be between 1 and 3."
  }
}

variable "node_max_size" {
  description = "Maximum node group size. The Lambda can scale up to this value."
  type        = number
  default     = 3

  validation {
    condition     = var.node_max_size >= 1 && var.node_max_size <= 3
    error_message = "node_max_size must be between 1 and 3."
  }
}

variable "node_capacity_type" {
  description = "Learner Lab supports On-Demand only."
  type        = string
  default     = "ON_DEMAND"

  validation {
    condition     = var.node_capacity_type == "ON_DEMAND"
    error_message = "The Learner Lab does not support Spot instances."
  }
}

variable "alarm_threshold" {
  description = "CPU percentage threshold for the node alarm."
  type        = number
  default     = 75

  validation {
    condition     = var.alarm_threshold > 0 && var.alarm_threshold <= 100
    error_message = "alarm_threshold must be between 1 and 100."
  }
}

check "scaling_contract" {
  assert {
    condition = (
      var.node_min_size <= var.node_count &&
      var.node_count <= var.node_max_size
    )
    error_message = "The node group must satisfy min_size <= node_count <= max_size."
  }
}
