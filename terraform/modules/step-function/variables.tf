variable "name" {
  type        = string
  description = "The name of the state machine"
}

variable "role_arn" {
  type        = string
  description = "The Amazon Resource Name (ARN) of the IAM role to use for this state machine"
}

variable "definition" {
  type        = string
  description = "The Amazon States Language definition of the state machine"
}

variable "log_group_arn" {
  type        = string
  description = "ARN of the CloudWatch Log Group for Step Functions execution history"
}

variable "tracing_enabled" {
  type        = bool
  default     = true
  description = "Defines whether AWS X-Ray tracing is enabled"
}

variable "include_execution_data" {
  type        = bool
  default     = true
  description = "Determines whether execution data is included in your log"
}

variable "log_level" {
  type        = string
  default     = "ALL"
  description = "Defines what execution history events will be logged (OFF, ALL, ERROR, FATAL)"
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Tags to apply to the Step Functions state machine"
}
