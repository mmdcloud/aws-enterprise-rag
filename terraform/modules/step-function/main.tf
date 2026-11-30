resource "aws_sfn_state_machine" "state_machine" {
  name       = var.name
  role_arn   = var.role_arn
  definition = var.definition

  tracing_configuration {
    enabled = var.tracing_enabled
  }

  logging_configuration {
    log_destination        = "${var.log_group_arn}:*"
    include_execution_data = var.include_execution_data
    level                  = var.log_level
  }

  tags = var.tags
}
