variable "log_group_name" {}
variable "retention_in_days" {}
variable "skip_destroy" {}
variable "kms_key_id" {
  type    = string
  default = null
}
variable "tags" {
  type    = map(string)
  default = {}
}