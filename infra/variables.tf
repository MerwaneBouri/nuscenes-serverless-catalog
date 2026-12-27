variable "aws_region" {
  description = "The AWS region to deploy resources in."
  type        = string
  default     = "eu-north-1"
}

variable "project_name" {
  type    = string
  default = "nuscenes-catalog-v0"
}

variable "metadata_bucket_name" {
  type = string
}

variable "table_name" {
  type    = string
  default = "nuscenes-metadata-v0"
}