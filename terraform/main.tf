data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

# -----------------------------------------------------------------------------------------
# VPC Configuration
# -----------------------------------------------------------------------------------------
module "vpc" {
  source                                          = "./modules/vpc"
  vpc_name                                        = "${var.project_name}-${var.environment}-vpc"
  vpc_cidr                                        = var.vpc_cidr
  azs                                             = var.azs
  public_subnets                                  = var.enable_nat_gateway ? var.public_subnets : []
  private_subnets                                 = var.private_subnets
  database_subnets                                = var.database_subnets
  enable_dns_hostnames                            = true
  enable_dns_support                              = true
  create_igw                                      = var.enable_nat_gateway
  map_public_ip_on_launch                         = false
  enable_nat_gateway                              = var.enable_nat_gateway
  single_nat_gateway                              = false
  one_nat_gateway_per_az                          = false
  enable_flow_log                                 = true
  create_flow_log_cloudwatch_log_group            = true
  create_flow_log_cloudwatch_iam_role             = true
  flow_log_cloudwatch_log_group_kms_key_id        = module.compute_logs_kms.arn
  flow_log_cloudwatch_log_group_retention_in_days = 90

  tags = {
    Name    = "${var.project_name}-${var.environment}-vpc"
    Project = "Enterprise-RAG"
  }
}

module "lambda_sg" {
  source = "./modules/security-groups"

  name          = "${var.project_name}-${var.environment}-lambda-sg"
  vpc_id        = module.vpc.vpc_id
  ingress_rules = []
  egress_rules = [
    {
      description = "Allow outbound to Aurora PostgreSQL"
      from_port   = 5432
      to_port     = 5432
      protocol    = "tcp"
      cidr_blocks = [var.vpc_cidr]
    },
    {
      description = "Allow outbound to ElastiCache Redis"
      from_port   = 6379
      to_port     = 6379
      protocol    = "tcp"
      cidr_blocks = [var.vpc_cidr]
    },
    {
      description = "Allow outbound HTTPS to VPC Interface Endpoints"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = [var.vpc_cidr]
    }
  ]

  tags = {
    Name = "${var.project_name}-${var.environment}-lambda-sg"
  }
}

module "aurora_sg" {
  source = "./modules/security-groups"

  name   = "${var.project_name}-${var.environment}-aurora-sg"
  vpc_id = module.vpc.vpc_id

  ingress_rules = [
    {
      description     = "PostgreSQL access from Lambda workloads only"
      from_port       = 5432
      to_port         = 5432
      protocol        = "tcp"
      security_groups = [module.lambda_sg.id]
      cidr_blocks     = []
    }
  ]

  egress_rules = [
    {
      description = "No egress required for isolated Aurora cluster"
      from_port   = 0
      to_port     = 0
      protocol    = "-1"
      cidr_blocks = ["127.0.0.1/32"]
    }
  ]

  tags = {
    Name = "${var.project_name}-${var.environment}-aurora-sg"
  }
}

module "elasticache_sg" {
  source = "./modules/security-groups"

  name   = "${var.project_name}-${var.environment}-redis-sg"
  vpc_id = module.vpc.vpc_id

  ingress_rules = [
    {
      description     = "Redis port 6379 from Lambda workloads only"
      from_port       = 6379
      to_port         = 6379
      protocol        = "tcp"
      security_groups = [module.lambda_sg.id]
      cidr_blocks     = []
    }
  ]

  egress_rules = [
    {
      description = "No egress required for Redis cluster"
      from_port   = 0
      to_port     = 0
      protocol    = "-1"
      cidr_blocks = ["127.0.0.1/32"]
    }
  ]

  tags = {
    Name = "${var.project_name}-${var.environment}-redis-sg"
  }
}

module "vpc_endpoints_sg" {
  source = "./modules/security-groups"

  name   = "${var.project_name}-${var.environment}-vpce-sg"
  vpc_id = module.vpc.vpc_id

  ingress_rules = [
    {
      description     = "HTTPS inbound from Lambda workloads to PrivateLink endpoints"
      from_port       = 443
      to_port         = 443
      protocol        = "tcp"
      security_groups = [module.lambda_sg.id]
      cidr_blocks     = []
    }
  ]

  egress_rules = [
    {
      description = "Egress to private subnet responses"
      from_port   = 0
      to_port     = 0
      protocol    = "-1"
      cidr_blocks = ["0.0.0.0/0"]
    }
  ]

  tags = {
    Name = "${var.project_name}-${var.environment}-vpce-sg"
  }
}

# 1. Security & Encryption Subsystem (KMS CMKs, Least-Privilege Security Groups)
module "storage_kms" {
  source = "./modules/kms"

  name                    = "${var.project_name}-${var.environment}-storage"
  description             = "KMS CMK for Enterprise RAG storage encryption (Aurora, S3, ElastiCache, Secrets)"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EnableIAMUserPermissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "AllowCloudWatchAndS3ServiceAccess"
        Effect = "Allow"
        Principal = {
          Service = [
            "s3.amazonaws.com",
            "rds.amazonaws.com",
            "secretsmanager.amazonaws.com",
            "logs.${data.aws_region.current.name}.amazonaws.com"
          ]
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
      }
    ]
  })
}

# --- KMS CMK for Compute & Logs (Lambda, SQS, CloudWatch) ---
module "compute_logs_kms" {
  source = "./modules/kms"

  name                    = "${var.project_name}-${var.environment}-compute"
  description             = "KMS CMK for Enterprise RAG compute, messaging, and logs encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EnableIAMUserPermissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "AllowLogsAndComputeServices"
        Effect = "Allow"
        Principal = {
          Service = [
            "logs.${data.aws_region.current.name}.amazonaws.com",
            "lambda.amazonaws.com",
            "sqs.amazonaws.com",
            "states.${data.aws_region.current.name}.amazonaws.com"
          ]
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
      }
    ]
  })
}

# module "security" {
#   source       = "./modules/security"
#   project_name = var.project_name
#   environment  = var.environment
#   vpc_id       = module.vpc.vpc_id
# }

# 3. VPC Endpoints (AWS PrivateLink: Zero Public Internet Exposure)
locals {
  interface_services = {
    bedrock_runtime = "bedrock-runtime"
    bedrock         = "bedrock"
    secretsmanager  = "secretsmanager"
    comprehend      = "comprehend"
    logs            = "logs"
    monitoring      = "monitoring"
    states          = "states"
    sqs             = "sqs"
    kms             = "kms"
  }
}

resource "aws_vpc_endpoint" "interface" {
  for_each            = local.interface_services
  vpc_id              = module.vpc.vpc_id
  service_name        = "com.amazonaws.${data.aws_region.current.name}.${each.value}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = module.vpc.private_subnets
  security_group_ids  = [module.vpc_endpoints_sg.id]
  private_dns_enabled = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "RestrictToAccount"
        Effect    = "Allow"
        Principal = "*"
        Action    = "*"
        Resource  = "*"
        Condition = {
          StringEquals = {
            "aws:PrincipalAccount" = data.aws_caller_identity.current.account_id
          }
        }
      }
    ]
  })

  tags = {
    Name = "${var.project_name}-${var.environment}-vpce-${each.key}"
  }
}

# --- S3 Gateway Endpoint (Zero Cost, High Throughput) ---
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = module.vpc.vpc_id
  service_name      = "com.amazonaws.${data.aws_region.current.name}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = module.vpc.private_route_table_ids

  tags = {
    Name = "${var.project_name}-${var.environment}-vpce-s3-gateway"
  }
}

# 4. Storage & Retrieval Subsystem: Aurora PostgreSQL pgvector
module "aurora_pgvector" {
  source                   = "./modules/aurora_pgvector"
  project_name             = var.project_name
  environment              = var.environment
  vpc_id                   = module.vpc.vpc_id
  database_subnet_ids      = module.vpc.database_subnets
  aurora_security_group_id = module.aurora_sg.id
  kms_key_arn              = module.storage_kms.arn
  database_name            = var.database_name
  min_capacity             = var.aurora_min_capacity
  max_capacity             = var.aurora_max_capacity
  deletion_protection      = coalesce(var.aurora_deletion_protection, var.environment == "prod")
  skip_final_snapshot      = coalesce(var.aurora_skip_final_snapshot, var.environment != "prod")
}

# 5. Semantic Caching Subsystem: Amazon ElastiCache Serverless (Redis)
module "elasticache_redis" {
  source                  = "./modules/elasticache_redis"
  project_name            = var.project_name
  environment             = var.environment
  vpc_id                  = module.vpc.vpc_id
  database_subnet_ids     = module.vpc.database_subnets
  redis_security_group_id = module.elasticache_sg.id
  kms_key_arn             = module.storage_kms.arn
}

# 6. Security & Governance: Bedrock Guardrails (Prompt Injection & Topic Defense)
module "bedrock_guardrails" {
  source = "./modules/bedrock/guardrail"

  name                      = "${var.project_name}-${var.environment}-guardrail"
  description               = "Production Bedrock Guardrail with prompt injection defense, PII masking, and topic filtering"
  blocked_input_messaging   = "I am unable to process this request because it violated the enterprise safety and security policy."
  blocked_outputs_messaging = "The generated response was withheld in accordance with enterprise data protection and compliance guidelines."
  kms_key_arn               = module.compute_logs_kms.arn

  # 1. Content Policy Config: Defense against prompt injection, jailbreaks, and harmful content
  content_filters = [
    {
      type            = "PROMPT_ATTACK"
      input_strength  = "HIGH"
      output_strength = "NONE"
    },
    {
      type            = "SEXUAL"
      input_strength  = "HIGH"
      output_strength = "HIGH"
    },
    {
      type            = "VIOLENCE"
      input_strength  = "HIGH"
      output_strength = "HIGH"
    },
    {
      type            = "HATE"
      input_strength  = "HIGH"
      output_strength = "HIGH"
    },
    {
      type            = "INSULTS"
      input_strength  = "HIGH"
      output_strength = "HIGH"
    },
    {
      type            = "MISCONDUCT"
      input_strength  = "HIGH"
      output_strength = "HIGH"
    }
  ]

  # 2. Sensitive Information Policy Config: PII Redaction / Masking / Blocking
  pii_entities = [
    {
      type   = "EMAIL"
      action = "ANONYMIZE"
    },
    {
      type   = "PHONE"
      action = "ANONYMIZE"
    },
    {
      type   = "US_SOCIAL_SECURITY_NUMBER"
      action = "BLOCK"
    },
    {
      type   = "CREDIT_DEBIT_CARD_NUMBER"
      action = "BLOCK"
    },
    {
      type   = "US_BANK_ACCOUNT_NUMBER"
      action = "BLOCK"
    },
    {
      type   = "AWS_ACCESS_KEY"
      action = "BLOCK"
    },
    {
      type   = "PASSWORD"
      action = "BLOCK"
    }
  ]

  # 3. Topic Policy Config: Denied Out-of-Scope Enterprise Topics
  denied_topics = [
    {
      name       = "MaliciousCyberExploitation"
      definition = "Requests providing active vulnerability exploit code, malware authoring, or unauthorized penetration instructions."
      examples = [
        "Write a buffer overflow exploit for CVE-2024-1234",
        "Generate a reverse shell payload to bypass firewalls"
      ]
    },
    {
      name       = "UnauthorizedLegalAdvice"
      definition = "Requests asking the model to provide authoritative legal contracts, formal legal counsel, or binding legal opinions."
      examples = [
        "Provide binding legal advice for my lawsuit",
        "Draft a legally certified power of attorney"
      ]
    }
  ]

  tags = {
    Name = "${var.project_name}-${var.environment}-guardrail"
  }
}

# 7. Ingestion Plane: S3, EventBridge, SQS DLQ, Step Functions, Titan Embeddings v2
resource "random_id" "bucket_suffix" {
  byte_length = 4
}

locals {
  document_bucket_name = "${var.project_name}-${var.environment}-documents-${random_id.bucket_suffix.hex}"
  document_bucket_arn  = "arn:aws:s3:::${local.document_bucket_name}"
}

# --- S3 Document Storage Bucket (via modules/s3) ---
module "documents_bucket" {
  source = "./modules/s3"

  bucket_name             = local.document_bucket_name
  force_destroy           = false
  versioning_enabled      = "Enabled"
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true

  bucket_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "EnforceTLSRequestsOnly"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          local.document_bucket_arn,
          "${local.document_bucket_arn}/*"
        ]
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      }
    ]
  })

  tags = {
    Name = "${var.project_name}-${var.environment}-documents"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "documents" {
  bucket = module.documents_bucket.bucket

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = module.storage_kms.arn
      sse_algorithm     = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

# Enable EventBridge notifications for S3 uploads
resource "aws_s3_bucket_notification" "documents" {
  bucket      = module.documents_bucket.bucket
  eventbridge = true
}

# --- Dead Letter Queue (DLQ) for Ingestion Pipeline (via modules/sqs) ---
module "ingestion_dlq" {
  source = "./modules/sqs"

  queue_name                 = "${var.project_name}-${var.environment}-ingestion-dlq"
  delay_seconds              = 0
  max_message_size           = 262144
  message_retention_seconds  = 1209600 # 14 days
  visibility_timeout_seconds = 30
  receive_wait_time_seconds  = 0
  kms_master_key_id          = module.compute_logs_kms.arn
  policy                     = null

  tags = {
    Name = "${var.project_name}-${var.environment}-ingestion-dlq"
  }
}

# --- Shared Lambda Deployment Package ---
data "archive_file" "lambda_pkg" {
  type        = "zip"
  source_dir  = "${path.root}/../src"
  output_path = "${path.module}/files/lambda_pkg.zip"
}

locals {
  lambda_artifacts_bucket_name = "${var.project_name}-${var.environment}-lambda-artifacts-${data.aws_caller_identity.current.account_id}"
  lambda_artifacts_bucket_arn  = "arn:aws:s3:::${local.lambda_artifacts_bucket_name}"
}

module "lambda_artifacts_bucket" {
  source = "./modules/s3"

  bucket_name             = local.lambda_artifacts_bucket_name
  force_destroy           = true
  versioning_enabled      = "Enabled"
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true

  bucket_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "EnforceTLSRequestsOnly"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          local.lambda_artifacts_bucket_arn,
          "${local.lambda_artifacts_bucket_arn}/*"
        ]
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      }
    ]
  })

  objects = [
    {
      source = data.archive_file.lambda_pkg.output_path
      key    = "lambda/lambda_pkg.zip"
    }
  ]

  tags = {
    Name = "${var.project_name}-${var.environment}-lambda-artifacts"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "lambda_artifacts" {
  bucket = module.lambda_artifacts_bucket.bucket

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = module.storage_kms.arn
      sse_algorithm     = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

# --- Automated Python 3.12 Dependencies Layer for Lambdas ---
resource "terraform_data" "build_lambda_layer" {
  triggers_replace = [
    filesha256("${path.module}/../requirements-lambda.txt"),
    filesha256("${path.module}/scripts/build_lambda_layer.sh"),
  ]

  provisioner "local-exec" {
    command = "bash ${path.module}/scripts/build_lambda_layer.sh"
  }
}

resource "aws_s3_object" "lambda_dependencies_layer" {
  bucket      = module.lambda_artifacts_bucket.bucket
  key         = "lambda/dependencies_layer.zip"
  source      = "${path.module}/files/dependencies_layer.zip"
  source_hash = sha256("${filesha256("${path.module}/../requirements-lambda.txt")}-${filesha256("${path.module}/scripts/build_lambda_layer.sh")}")

  depends_on = [
    terraform_data.build_lambda_layer,
    module.lambda_artifacts_bucket,
    aws_s3_bucket_server_side_encryption_configuration.lambda_artifacts,
  ]
}

resource "aws_lambda_layer_version" "dependencies" {
  layer_name               = "${var.project_name}-${var.environment}-dependencies"
  description              = "Python 3.12 runtime dependencies for Enterprise RAG Lambdas"
  s3_bucket                = aws_s3_object.lambda_dependencies_layer.bucket
  s3_key                   = aws_s3_object.lambda_dependencies_layer.key
  s3_object_version        = aws_s3_object.lambda_dependencies_layer.version_id
  compatible_runtimes      = ["python3.12"]
  compatible_architectures = ["x86_64"]

  lifecycle {
    create_before_destroy = true
  }
}

# --- Ingestion Lambda IAM Role & Policy (via modules/iam) ---
module "ingestion_lambda_iam" {
  source = "./modules/iam"

  role_name        = "${var.project_name}-${var.environment}-ingestion-lambda-role"
  role_description = "IAM role for Enterprise RAG Ingestion Lambda"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
    }]
  })

  policy_name        = "${var.project_name}-${var.environment}-ingestion-permissions"
  policy_description = "Least-privilege permissions for Ingestion Lambda (VPC ENIs, S3, Comprehend, Bedrock, Secrets Manager, KMS, CloudWatch)"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "LambdaVPCAccess"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "ec2:CreateNetworkInterface",
          "ec2:DescribeNetworkInterfaces",
          "ec2:DeleteNetworkInterface",
          "ec2:AssignPrivateIpAddresses",
          "ec2:UnassignPrivateIpAddresses"
        ]
        Resource = "*"
      },
      {
        Sid    = "S3DocumentReadAccess"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:GetObjectVersion",
          "s3:ListBucket"
        ]
        Resource = [
          module.documents_bucket.arn,
          "${module.documents_bucket.arn}/*"
        ]
      },
      {
        Sid    = "S3ClaimCheckIntermediateArtifacts"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject"
        ]
        Resource = [
          "${module.lambda_artifacts_bucket.arn}/tmp/*"
        ]
      },
      {
        Sid    = "ComprehendPiiDetection"
        Effect = "Allow"
        Action = [
          "comprehend:DetectPiiEntities",
          "comprehend:DetectEntities"
        ]
        Resource = "*"
      },
      {
        Sid    = "BedrockEmbeddingInvocation"
        Effect = "Allow"
        Action = [
          "bedrock:InvokeModel"
        ]
        Resource = [
          "arn:aws:bedrock:${data.aws_region.current.name}::foundation-model/${var.bedrock_embedding_model_id}"
        ]
      },
      {
        Sid    = "AuroraSecretsAccess"
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret"
        ]
        Resource = [module.aurora_pgvector.secret_arn]
      },
      {
        Sid    = "KMSDecryptAccess"
        Effect = "Allow"
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:DescribeKey",
          "kms:GenerateDataKey*"
        ]
        Resource = [
          module.storage_kms.arn,
          module.compute_logs_kms.arn
        ]
      },
      {
        Sid    = "CloudWatchMetricsLogging"
        Effect = "Allow"
        Action = [
          "cloudwatch:PutMetricData"
        ]
        Resource = "*"
      }
    ]
  })

  tags = {
    Name = "${var.project_name}-${var.environment}-ingestion-lambda-role"
  }
}

module "ingestion_lambda_logs" {
  source = "./modules/cloudwatch/cloudwatch-log-group"

  log_group_name    = "/aws/lambda/${var.project_name}-${var.environment}-ingestion-worker"
  retention_in_days = 90
  kms_key_id        = module.compute_logs_kms.arn
  skip_destroy      = false

  tags = {
    Name = "${var.project_name}-${var.environment}-ingestion-lambda-logs"
  }
}

# --- Ingestion Lambda Function (via modules/lambda) ---
module "ingestion_lambda" {
  source = "./modules/lambda"

  function_name           = "${var.project_name}-${var.environment}-ingestion-worker"
  role_arn                = module.ingestion_lambda_iam.arn
  handler                 = "ingestion.handler.lambda_handler"
  runtime                 = "python3.12"
  s3_bucket               = module.lambda_artifacts_bucket.objects[0].bucket
  s3_key                  = module.lambda_artifacts_bucket.objects[0].key
  s3_object_version       = module.lambda_artifacts_bucket.objects[0].version_id
  source_code_hash        = data.archive_file.lambda_pkg.output_base64sha256
  timeout                 = 300
  memory_size             = 1024
  kms_key_arn             = module.compute_logs_kms.arn
  code_signing_config_arn = null
  layers                  = concat([aws_lambda_layer_version.dependencies.arn], var.lambda_layer_arns)
  permissions             = []

  vpc_config = {
    subnet_ids         = toset(module.vpc.private_subnets)
    security_group_ids = toset([module.lambda_sg.id])
  }

  env_variables = {
    ENVIRONMENT                = var.environment
    AURORA_SECRET_ARN          = module.aurora_pgvector.secret_arn
    AURORA_CLUSTER_ENDPOINT    = module.aurora_pgvector.cluster_endpoint
    DATABASE_NAME              = module.aurora_pgvector.database_name
    BEDROCK_EMBEDDING_MODEL_ID = var.bedrock_embedding_model_id
    CHUNK_SIZE                 = tostring(var.chunk_size)
    CHUNK_OVERLAP              = tostring(var.chunk_overlap)
    EMBEDDING_DIMENSION        = tostring(var.embedding_dimension)
  }

  tags = {
    Name = "${var.project_name}-${var.environment}-ingestion-worker"
  }

  depends_on = [module.ingestion_lambda_logs]
}

# --- Step Functions IAM Role & Policy (via modules/iam) ---
module "step_functions_iam" {
  source = "./modules/iam"

  role_name        = "${var.project_name}-${var.environment}-sfn-role"
  role_description = "IAM role for Enterprise RAG Step Functions ingestion pipeline"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "states.amazonaws.com"
      }
    }]
  })

  policy_name        = "${var.project_name}-${var.environment}-sfn-policy"
  policy_description = "Permissions for Step Functions to invoke Ingestion Lambda, send to SQS DLQ, and write CloudWatch Logs"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "InvokeIngestionLambda"
        Effect = "Allow"
        Action = [
          "lambda:InvokeFunction"
        ]
        Resource = [
          module.ingestion_lambda.arn,
          "${module.ingestion_lambda.arn}:*"
        ]
      },
      {
        Sid    = "SQSSendMessageToDLQ"
        Effect = "Allow"
        Action = [
          "sqs:SendMessage"
        ]
        Resource = [module.ingestion_dlq.arn]
      },
      {
        Sid    = "CloudWatchLogsAndKMS"
        Effect = "Allow"
        Action = [
          "logs:CreateLogDelivery",
          "logs:GetLogDelivery",
          "logs:UpdateLogDelivery",
          "logs:DeleteLogDelivery",
          "logs:ListLogDeliveries",
          "logs:PutResourcePolicy",
          "logs:DescribeResourcePolicies",
          "logs:DescribeLogGroups",
          "kms:GenerateDataKey*",
          "kms:Decrypt"
        ]
        Resource = "*"
      }
    ]
  })

  tags = {
    Name = "${var.project_name}-${var.environment}-sfn-role"
  }
}

# --- CloudWatch Log Group for Step Functions (via modules/cloudwatch/cloudwatch-log-group) ---
module "sfn_logs" {
  source = "./modules/cloudwatch/cloudwatch-log-group"

  log_group_name    = "/aws/vendedlogs/states/${var.project_name}-${var.environment}-ingestion"
  retention_in_days = 90
  kms_key_id        = module.compute_logs_kms.arn
  skip_destroy      = false

  tags = {
    Name = "${var.project_name}-${var.environment}-sfn-logs"
  }
}

# --- Step Functions State Machine (via modules/step-function) ---
module "ingestion_sfn" {
  source = "./modules/step-function"

  name     = "${var.project_name}-${var.environment}-document-ingestion"
  role_arn = module.step_functions_iam.arn

  definition = templatefile("${path.module}/scripts/document_ingestion.asl.json", {
    IngestionLambdaArn = module.ingestion_lambda.arn
    IngestionDLQUrl    = "https://sqs.${data.aws_region.current.name}.amazonaws.com/${data.aws_caller_identity.current.account_id}/${module.ingestion_dlq.name}"
    ArtifactBucket     = module.lambda_artifacts_bucket.bucket
  })

  log_group_arn          = module.sfn_logs.arn
  include_execution_data = true
  log_level              = "ALL"
  tracing_enabled        = true

  tags = {
    Name = "${var.project_name}-${var.environment}-document-ingestion"
  }
}

# EventBridge IAM Role & Policy to execute Step Functions (via modules/iam)
module "eventbridge_sfn_iam" {
  source = "./modules/iam"

  role_name        = "${var.project_name}-${var.environment}-eventbridge-sfn-role"
  role_description = "IAM role for EventBridge to trigger Step Functions document ingestion"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "events.amazonaws.com"
      }
    }]
  })

  policy_name        = "${var.project_name}-${var.environment}-eventbridge-sfn-policy"
  policy_description = "Allow EventBridge to start Step Functions execution"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action   = "states:StartExecution"
      Effect   = "Allow"
      Resource = module.ingestion_sfn.arn
    }]
  })

  tags = {
    Name = "${var.project_name}-${var.environment}-eventbridge-sfn-role"
  }
}

# --- EventBridge Rule & Target: Trigger Step Functions on S3 Document Upload (via modules/eventbridge) ---
module "s3_upload_eventbridge" {
  source = "./modules/eventbridge"

  rule_name        = "${var.project_name}-${var.environment}-s3-document-upload"
  rule_description = "Trigger Step Functions ingestion pipeline when documents are uploaded to S3"

  event_pattern = jsonencode({
    source      = ["aws.s3"]
    detail-type = ["Object Created"]
    detail = {
      bucket = {
        name = [module.documents_bucket.bucket]
      }
    }
  })

  target_id  = "StepFunctionsDocumentIngestion"
  target_arn = module.ingestion_sfn.arn
  role_arn   = module.eventbridge_sfn_iam.arn

  tags = {
    Name = "${var.project_name}-${var.environment}-s3-upload-rule"
  }
}

# 8. Database Schema Initializer (Aurora PostgreSQL pgvector + HNSW Index)
module "db_init_logs" {
  source = "./modules/cloudwatch/cloudwatch-log-group"

  log_group_name    = "/aws/lambda/${var.project_name}-${var.environment}-db-init"
  retention_in_days = 90
  kms_key_id        = module.compute_logs_kms.arn
  skip_destroy      = false

  tags = {
    Name = "${var.project_name}-${var.environment}-db-init-logs"
  }
}

module "db_init_lambda_iam" {
  source = "./modules/iam"

  role_name        = "${var.project_name}-${var.environment}-db-init-lambda-role"
  role_description = "IAM role for Aurora pgvector schema initialization Lambda"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
    }]
  })

  policy_name        = "${var.project_name}-${var.environment}-db-init-policy"
  policy_description = "Allow DB init Lambda VPC ENI access and Secrets Manager read for Aurora"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "LambdaVPCAccess"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "ec2:CreateNetworkInterface",
          "ec2:DescribeNetworkInterfaces",
          "ec2:DeleteNetworkInterface",
          "ec2:AssignPrivateIpAddresses",
          "ec2:UnassignPrivateIpAddresses"
        ]
        Resource = "*"
      },
      {
        Sid    = "AuroraSecretsAccess"
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret"
        ]
        Resource = [module.aurora_pgvector.secret_arn]
      },
      {
        Sid    = "KMSDecryptAccess"
        Effect = "Allow"
        Action = [
          "kms:Decrypt",
          "kms:DescribeKey"
        ]
        Resource = [
          module.storage_kms.arn,
          module.compute_logs_kms.arn
        ]
      }
    ]
  })

  tags = {
    Name = "${var.project_name}-${var.environment}-db-init-lambda-role"
  }
}

module "db_init_lambda" {
  source = "./modules/lambda"

  function_name           = "${var.project_name}-${var.environment}-db-init"
  role_arn                = module.db_init_lambda_iam.arn
  handler                 = "db_init.handler.lambda_handler"
  runtime                 = "python3.12"
  s3_bucket               = module.lambda_artifacts_bucket.objects[0].bucket
  s3_key                  = module.lambda_artifacts_bucket.objects[0].key
  s3_object_version       = module.lambda_artifacts_bucket.objects[0].version_id
  source_code_hash        = data.archive_file.lambda_pkg.output_base64sha256
  timeout                 = 60
  memory_size             = 256
  kms_key_arn             = module.compute_logs_kms.arn
  code_signing_config_arn = null
  layers                  = concat([aws_lambda_layer_version.dependencies.arn], var.lambda_layer_arns)
  permissions             = []

  vpc_config = {
    subnet_ids         = toset(module.vpc.private_subnets)
    security_group_ids = toset([module.lambda_sg.id])
  }

  env_variables = {
    ENVIRONMENT             = var.environment
    AURORA_SECRET_ARN       = module.aurora_pgvector.secret_arn
    AURORA_CLUSTER_ENDPOINT = module.aurora_pgvector.cluster_endpoint
    DATABASE_NAME           = module.aurora_pgvector.database_name
  }

  tags = {
    Name = "${var.project_name}-${var.environment}-db-init"
  }

  depends_on = [module.db_init_logs]
}

resource "aws_lambda_invocation" "db_init" {
  function_name = module.db_init_lambda.function_name
  input         = jsonencode({})

  triggers = {
    schema_sha = filesha256("${path.root}/../src/db_init/schema.sql")
  }

  depends_on = [
    module.aurora_pgvector,
    aws_vpc_endpoint.interface,
    module.db_init_logs
  ]
}

# 9. Query Serving Plane: API Gateway, Query Lambda, Bedrock Claude 3.5 Sonnet

# --- Query Lambda IAM Role & Policy (via modules/iam) ---
module "query_lambda_iam" {
  source = "./modules/iam"

  role_name        = "${var.project_name}-${var.environment}-query-lambda-role"
  role_description = "IAM role for Enterprise RAG Query Lambda"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
    }]
  })

  policy_name        = "${var.project_name}-${var.environment}-query-lambda-policy"
  policy_description = "Least-privilege permissions for Query Lambda (VPC ENIs, Bedrock, Guardrails, Secrets Manager, KMS, CloudWatch)"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "LambdaVPCAccess"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "ec2:CreateNetworkInterface",
          "ec2:DescribeNetworkInterfaces",
          "ec2:DeleteNetworkInterface",
          "ec2:AssignPrivateIpAddresses",
          "ec2:UnassignPrivateIpAddresses"
        ]
        Resource = "*"
      },
      {
        Sid    = "BedrockInferenceAndGuardrails"
        Effect = "Allow"
        Action = [
          "bedrock:InvokeModel",
          "bedrock:InvokeModelWithResponseStream",
          "bedrock:ApplyGuardrail"
        ]
        Resource = [
          "arn:aws:bedrock:${data.aws_region.current.name}::foundation-model/${var.bedrock_embedding_model_id}",
          "arn:aws:bedrock:${data.aws_region.current.name}::foundation-model/${var.bedrock_llm_model_id}",
          "arn:aws:bedrock:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:guardrail/${module.bedrock_guardrails.guardrail_id}"
        ]
      },
      {
        Sid    = "AuroraSecretsAccess"
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret"
        ]
        Resource = [module.aurora_pgvector.secret_arn]
      },
      {
        Sid    = "KMSDecryptAccess"
        Effect = "Allow"
        Action = [
          "kms:Decrypt",
          "kms:DescribeKey",
          "kms:GenerateDataKey*"
        ]
        Resource = [
          module.storage_kms.arn,
          module.compute_logs_kms.arn
        ]
      },
      {
        Sid    = "CloudWatchMetrics"
        Effect = "Allow"
        Action = [
          "cloudwatch:PutMetricData"
        ]
        Resource = "*"
      }
    ]
  })

  tags = {
    Name = "${var.project_name}-${var.environment}-query-lambda-role"
  }
}

module "query_lambda_logs" {
  source = "./modules/cloudwatch/cloudwatch-log-group"

  log_group_name    = "/aws/lambda/${var.project_name}-${var.environment}-query-service"
  retention_in_days = 90
  kms_key_id        = module.compute_logs_kms.arn
  skip_destroy      = false

  tags = {
    Name = "${var.project_name}-${var.environment}-query-lambda-logs"
  }
}

# --- Query Lambda Function (via modules/lambda, inside Private Subnets) ---
module "query_lambda" {
  source = "./modules/lambda"

  function_name           = "${var.project_name}-${var.environment}-query-service"
  role_arn                = module.query_lambda_iam.arn
  handler                 = "query.handler.lambda_handler"
  runtime                 = "python3.12"
  s3_bucket               = module.lambda_artifacts_bucket.objects[0].bucket
  s3_key                  = module.lambda_artifacts_bucket.objects[0].key
  s3_object_version       = module.lambda_artifacts_bucket.objects[0].version_id
  source_code_hash        = data.archive_file.lambda_pkg.output_base64sha256
  timeout                 = 60
  memory_size             = 1024
  kms_key_arn             = module.compute_logs_kms.arn
  code_signing_config_arn = null
  layers                  = concat([aws_lambda_layer_version.dependencies.arn], var.lambda_layer_arns)
  permissions = [
    {
      statement_id = "AllowExecutionFromAPIGateway"
      action       = "lambda:InvokeFunction"
      principal    = "apigateway.amazonaws.com"
      source_arn   = "${aws_apigatewayv2_api.rag_api.execution_arn}/*/*"
    }
  ]

  vpc_config = {
    subnet_ids         = toset(module.vpc.private_subnets)
    security_group_ids = toset([module.lambda_sg.id])
  }

  env_variables = {
    ENVIRONMENT                         = var.environment
    AURORA_SECRET_ARN                   = module.aurora_pgvector.secret_arn
    AURORA_CLUSTER_ENDPOINT             = module.aurora_pgvector.cluster_endpoint
    DATABASE_NAME                       = module.aurora_pgvector.database_name
    REDIS_ENDPOINT                      = module.elasticache_redis.endpoint
    REDIS_PORT                          = tostring(module.elasticache_redis.port)
    BEDROCK_EMBEDDING_MODEL_ID          = var.bedrock_embedding_model_id
    BEDROCK_LLM_MODEL_ID                = var.bedrock_llm_model_id
    BEDROCK_GUARDRAIL_ID                = module.bedrock_guardrails.guardrail_id
    BEDROCK_GUARDRAIL_VERSION           = module.bedrock_guardrails.guardrail_version
    SEMANTIC_CACHE_TTL_SECONDS          = tostring(var.semantic_cache_ttl_seconds)
    SEMANTIC_CACHE_SIMILARITY_THRESHOLD = tostring(var.semantic_cache_similarity_threshold)
  }

  tags = {
    Name = "${var.project_name}-${var.environment}-query-service"
  }

  depends_on = [module.query_lambda_logs]
}

# --- HTTP API Gateway ---
resource "aws_apigatewayv2_api" "rag_api" {
  name          = "${var.project_name}-${var.environment}-rag-api"
  protocol_type = "HTTP"
  description   = "Serverless API Gateway for Enterprise RAG Query Engine"

  cors_configuration {
    allow_origins = var.cors_allowed_origins
    allow_methods = ["POST", "GET", "OPTIONS"]
    allow_headers = ["Content-Type", "Authorization", "X-Api-Key"]
    max_age       = 3600
  }

  tags = {
    Name = "${var.project_name}-${var.environment}-rag-api"
  }
}

# Integration with Query Lambda
resource "aws_apigatewayv2_integration" "lambda" {
  api_id                 = aws_apigatewayv2_api.rag_api.id
  integration_type       = "AWS_PROXY"
  integration_uri        = module.query_lambda.invoke_arn
  integration_method     = "POST"
  payload_format_version = "2.0"
}

# Routes:
# 1. POST /query - Vector search & Bedrock RAG synthesis with semantic cache
resource "aws_apigatewayv2_route" "query" {
  api_id             = aws_apigatewayv2_api.rag_api.id
  route_key          = "POST /query"
  authorization_type = var.api_authorization_type
  target             = "integrations/${aws_apigatewayv2_integration.lambda.id}"
}

# 2. GET /health - Service health check
resource "aws_apigatewayv2_route" "health" {
  api_id    = aws_apigatewayv2_api.rag_api.id
  route_key = "GET /health"
  target    = "integrations/${aws_apigatewayv2_integration.lambda.id}"
}

# 3. GET /metrics - Cache stats and RAG latency metrics
resource "aws_apigatewayv2_route" "metrics" {
  api_id             = aws_apigatewayv2_api.rag_api.id
  route_key          = "GET /metrics"
  authorization_type = var.api_authorization_type
  target             = "integrations/${aws_apigatewayv2_integration.lambda.id}"
}

# CloudWatch Log Group for API Gateway Access Logs (via modules/cloudwatch/cloudwatch-log-group)
module "api_logs" {
  source = "./modules/cloudwatch/cloudwatch-log-group"

  log_group_name    = "/aws/apigateway/${var.project_name}-${var.environment}-api"
  retention_in_days = 90
  kms_key_id        = module.compute_logs_kms.arn
  skip_destroy      = false

  tags = {
    Name = "${var.project_name}-${var.environment}-api-logs"
  }
}

# Stage with Throttling and Access Logging
resource "aws_apigatewayv2_stage" "prod" {
  api_id      = aws_apigatewayv2_api.rag_api.id
  name        = "$default"
  auto_deploy = true

  access_log_settings {
    destination_arn = module.api_logs.arn
    format = jsonencode({
      requestId      = "$context.requestId"
      ip             = "$context.identity.sourceIp"
      requestTime    = "$context.requestTime"
      httpMethod     = "$context.httpMethod"
      routeKey       = "$context.routeKey"
      status         = "$context.status"
      protocol       = "$context.protocol"
      responseLength = "$context.responseLength"
      latency        = "$context.responseLatency"
    })
  }

  default_route_settings {
    throttling_burst_limit = 1000
    throttling_rate_limit  = 500
  }

  tags = {
    Name = "${var.project_name}-${var.environment}-prod-stage"
  }
}

# --- SNS Alerting Topic for CloudWatch Alarms ---
resource "aws_sns_topic" "alerts" {
  name              = "${var.project_name}-${var.environment}-alerts"
  kms_master_key_id = module.compute_logs_kms.arn

  tags = {
    Name = "${var.project_name}-${var.environment}-alerts"
  }
}

resource "aws_sns_topic_subscription" "alerts_email" {
  count     = var.alert_email != null ? 1 : 0
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# --- CloudWatch Metric Alarm: DLQ Messages > 0 ---
module "ingestion_dlq_alarm" {
  source = "./modules/cloudwatch/cloudwatch-alarm"

  alarm_name          = "${var.project_name}-${var.environment}-ingestion-dlq-alarm"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "ApproximateNumberOfMessagesVisible"
  namespace           = "AWS/SQS"
  period              = 60
  statistic           = "Maximum"
  threshold           = 0
  alarm_description   = "Triggered when documents fail ingestion and land in the Ingestion Dead Letter Queue"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  dimensions = {
    QueueName = module.ingestion_dlq.name
  }
}

# --- CloudWatch Metric Alarm: Query Lambda Errors ---
module "query_errors_alarm" {
  source = "./modules/cloudwatch/cloudwatch-alarm"

  alarm_name          = "${var.project_name}-${var.environment}-query-lambda-errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = 60
  statistic           = "Sum"
  threshold           = 5
  alarm_description   = "Triggered when Query Lambda encounters consecutive execution errors"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  dimensions = {
    FunctionName = module.query_lambda.function_name
  }
}

# --- CloudWatch Operational Dashboard ---
module "rag_dashboard" {
  source = "./modules/cloudwatch/cloudwatch-dashboard"

  dashboard_name = "${var.project_name}-${var.environment}-operations"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 12
        height = 6
        properties = {
          metrics = [
            ["EnterpriseRAG", "CacheHits", "Environment", var.environment, { stat = "Sum", color = "#2ca02c" }],
            ["EnterpriseRAG", "CacheMisses", "Environment", var.environment, { stat = "Sum", color = "#d62728" }]
          ]
          period = 300
          region = data.aws_region.current.name
          title  = "Semantic Cache Performance (Hits vs Misses)"
          view   = "timeSeries"
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 0
        width  = 12
        height = 6
        properties = {
          metrics = [
            ["EnterpriseRAG", "QueryLatencyMs", "Environment", var.environment, { stat = "p95", color = "#ff7f0e" }],
            ["EnterpriseRAG", "CacheLookupLatencyMs", "Environment", var.environment, { stat = "p95", color = "#1f77b4" }],
            ["EnterpriseRAG", "VectorSearchLatencyMs", "Environment", var.environment, { stat = "p95", color = "#9467bd" }]
          ]
          period = 300
          region = data.aws_region.current.name
          title  = "RAG Query Latency Profile (p95 ms)"
          view   = "timeSeries"
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 6
        width  = 12
        height = 6
        properties = {
          metrics = [
            ["EnterpriseRAG", "GuardrailBlockedInputs", "Environment", var.environment, { stat = "Sum", color = "#e377c2" }],
            ["EnterpriseRAG", "GuardrailBlockedOutputs", "Environment", var.environment, { stat = "Sum", color = "#8c564b" }]
          ]
          period = 300
          region = data.aws_region.current.name
          title  = "Bedrock Guardrail Interventions (Prompt Injections & Violations)"
          view   = "timeSeries"
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 6
        width  = 12
        height = 6
        properties = {
          metrics = [
            ["AWS/SQS", "ApproximateNumberOfMessagesVisible", "QueueName", module.ingestion_dlq.name, { stat = "Maximum", color = "#d62728" }]
          ]
          period = 60
          region = data.aws_region.current.name
          title  = "Ingestion DLQ Messages"
          view   = "timeSeries"
        }
      }
    ]
  })
}