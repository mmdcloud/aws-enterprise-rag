variable "vpc_name" {}
variable "vpc_cidr" {}
variable "azs" {}
variable "public_subnets" {}
variable "private_subnets" {}
variable "database_subnets" {}
variable "enable_dns_hostnames" {}
variable "enable_dns_support" {}
variable "create_igw" {}
variable "map_public_ip_on_launch" {}
variable "enable_nat_gateway" {}
variable "single_nat_gateway" {}
variable "one_nat_gateway_per_az" {}
variable "enable_flow_log" {
  type    = bool
  default = false
}
variable "create_flow_log_cloudwatch_log_group" {
  type    = bool
  default = false
}
variable "create_flow_log_cloudwatch_iam_role" {
  type    = bool
  default = false
}
variable "flow_log_cloudwatch_log_group_kms_key_id" {
  type    = string
  default = null
}
variable "flow_log_cloudwatch_log_group_retention_in_days" {
  type    = number
  default = 90
}
variable "tags" {
  type    = map(string)
  default = {}
}