variable "aws_region" {
  description = "AWS region (must be us-east-1 in AWS Academy Learner Lab)"
  type        = string
  default     = "us-east-1"
}

variable "project_prefix" {
  description = "Prefix for naming AWS resources"
  type        = string
  default     = "lab6-shop"
}

variable "my_ip_cidr" {
  description = "Your public IP in CIDR format for SSH port 22, e.g. 203.0.113.10/32"
  type        = string
}

variable "repo_url" {
  description = "Git repository URL with the lab6 code"
  type        = string
}

variable "repo_branch" {
  description = "Git branch to checkout on EC2 instances"
  type        = string
  default     = "main"
}

variable "db_username" {
  description = "Master username for Amazon RDS MySQL"
  type        = string
  default     = "admin"
}

variable "db_password" {
  description = "Master password for Amazon RDS MySQL"
  type        = string
  sensitive   = true
}

variable "decision_delay" {
  description = "DECISION_DELAY in seconds for Shop coordinator"
  type        = number
  default     = 0
}

variable "ssh_public_key_path" {
  description = "Path to public SSH key for EC2 instances"
  type        = string
  default     = "~/.ssh/id_ed25519_lab6.pub"
}