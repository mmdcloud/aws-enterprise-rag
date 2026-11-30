variable "rule_name" {}
variable "rule_description" {}
variable "event_pattern" {}
variable "target_arn" {}
variable "target_id" {}
variable "role_arn" {
  type    = string
  default = null
}
variable "tags" {
  type    = map(string)
  default = {}
}