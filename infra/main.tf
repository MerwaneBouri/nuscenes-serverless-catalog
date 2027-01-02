resource "aws_s3_bucket" "metadata" {
  bucket = var.metadata_bucket_name
}

resource "aws_s3_bucket_public_access_block" "metadata" {
  bucket                  = aws_s3_bucket.metadata.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_dynamodb_table" "catalog" {
  name         = var.table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "PK"
  range_key    = "SK"

  attribute {
    name = "PK"
    type = "S"
  }

  attribute {
    name = "SK"
    type = "S"
  }

  attribute {
    name = "GSI1PK"
    type = "S"
  }

  attribute {
    name = "GSI1SK"
    type = "S"
  }

  global_secondary_index {
    name            = "GSI1"
    hash_key        = "GSI1PK"
    range_key       = "GSI1SK"
    projection_type = "ALL"
  }
}

data "archive_file" "ingest_zip" {
  type        = "zip"
  source_file = "${path.module}/../lambdas/ingest/handler.py"
  output_path = "${path.module}/ingest_lambda.zip"
}

resource "aws_iam_role" "ingest_lambda" {
  name = "${var.project_name}-ingest-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role_policy" "ingest_lambda" {
  name = "${var.project_name}-ingest-policy"
  role = aws_iam_role.ingest_lambda.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = ["s3:GetObject"]
        Resource = [
          "${aws_s3_bucket.metadata.arn}/v1.0-mini/*",
          "${aws_s3_bucket.metadata.arn}/media/v1.0-mini/*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "dynamodb:PutItem",
          "dynamodb:BatchWriteItem",
          "dynamodb:UpdateItem"
        ]
        Resource = aws_dynamodb_table.catalog.arn
      },
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:${var.aws_region}:*:*"
      }
    ]
  })
}

resource "aws_lambda_function" "ingest" {
  function_name    = "${var.project_name}-ingest"
  role             = aws_iam_role.ingest_lambda.arn
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  filename         = data.archive_file.ingest_zip.output_path
  source_code_hash = data.archive_file.ingest_zip.output_base64sha256
  timeout          = 30
  memory_size      = 512

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.catalog.name
    }
  }
}

resource "aws_lambda_permission" "allow_s3" {
  statement_id  = "AllowExecutionFromS3Bucket"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.ingest.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.metadata.arn
}

resource "aws_s3_bucket_notification" "metadata_upload" {
  bucket = aws_s3_bucket.metadata.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.ingest.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "v1.0-mini/"
    filter_suffix       = "scene.json"
  }
  lambda_function {
    lambda_function_arn = aws_lambda_function.ingest.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "v1.0-mini/"
    filter_suffix       = "log.json"
  }

  depends_on = [aws_lambda_permission.allow_s3]
}

# --- Query Lambda Packaging ---
data "archive_file" "query_zip" {
  type        = "zip"
  source_file = "${path.module}/../lambdas/query/handler.py"
  output_path = "${path.module}/query_lambda.zip"
}

# --- Query IAM Role (read-only on table + GSI1, plus Scan for GET /scenes) ---
resource "aws_iam_role" "query_lambda" {
  name = "${var.project_name}-query-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role_policy" "query_lambda" {
  name = "${var.project_name}-query-policy"
  role = aws_iam_role.query_lambda.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "dynamodb:Query",
          "dynamodb:Scan"
        ]
        Resource = [
          aws_dynamodb_table.catalog.arn,
          "${aws_dynamodb_table.catalog.arn}/index/GSI1"
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "${aws_s3_bucket.metadata.arn}/media/v1.0-mini/*"
      },
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:${var.aws_region}:*:*"
      }
    ]
  })
}

# --- Query Lambda Function ---
resource "aws_lambda_function" "query" {
  function_name    = "${var.project_name}-query"
  role             = aws_iam_role.query_lambda.arn
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  filename         = data.archive_file.query_zip.output_path
  source_code_hash = data.archive_file.query_zip.output_base64sha256

  environment {
    variables = {
      TABLE_NAME   = aws_dynamodb_table.catalog.name
      MEDIA_BUCKET = aws_s3_bucket.metadata.id
    }
  }
}

# --- HTTP API (API Gateway v2) ---
resource "aws_apigatewayv2_api" "catalog" {
  name          = "${var.project_name}-http-api"
  protocol_type = "HTTP"

  cors_configuration {
    allow_origins = ["http://localhost:5500", "http://127.0.0.1:5500"]
    allow_methods = ["GET", "OPTIONS"]
    allow_headers = ["content-type"]
    max_age       = 3600
  }
}

resource "aws_apigatewayv2_integration" "query_scenes" {
  api_id                 = aws_apigatewayv2_api.catalog.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.query.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "get_scenes_by_log" {
  api_id    = aws_apigatewayv2_api.catalog.id
  route_key = "GET /logs/{log_token}/scenes"
  target    = "integrations/${aws_apigatewayv2_integration.query_scenes.id}"
}

resource "aws_apigatewayv2_route" "list_scenes" {
  api_id    = aws_apigatewayv2_api.catalog.id
  route_key = "GET /scenes"
  target    = "integrations/${aws_apigatewayv2_integration.query_scenes.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.catalog.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = 20
    throttling_rate_limit  = 10
  }
}

resource "aws_lambda_permission" "allow_apigw_query" {
  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.query.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.catalog.execution_arn}/*/*"
}

# --- Get Scene Lambda Packaging ---
data "archive_file" "get_scene_zip" {
  type        = "zip"
  source_file = "${path.module}/../lambdas/get_scene/handler.py"
  output_path = "${path.module}/get_scene_lambda.zip"
}

# --- Get Scene IAM Role (GetItem only) ---
resource "aws_iam_role" "get_scene_lambda" {
  name = "${var.project_name}-get-scene-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role_policy" "get_scene_lambda" {
  name = "${var.project_name}-get-scene-policy"
  role = aws_iam_role.get_scene_lambda.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem"]
        Resource = aws_dynamodb_table.catalog.arn
      },
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:${var.aws_region}:*:*"
      }
    ]
  })
}

# --- Get Scene Lambda Function ---
resource "aws_lambda_function" "get_scene" {
  function_name    = "${var.project_name}-get-scene"
  role             = aws_iam_role.get_scene_lambda.arn
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  filename         = data.archive_file.get_scene_zip.output_path
  source_code_hash = data.archive_file.get_scene_zip.output_base64sha256

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.catalog.name
    }
  }
}

# --- Route HTTP API ---
resource "aws_apigatewayv2_integration" "get_scene" {
  api_id                 = aws_apigatewayv2_api.catalog.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.get_scene.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "get_scene" {
  api_id    = aws_apigatewayv2_api.catalog.id
  route_key = "GET /scenes/{token}"
  target    = "integrations/${aws_apigatewayv2_integration.get_scene.id}"
}

resource "aws_lambda_permission" "allow_apigw_get_scene" {
  statement_id  = "AllowExecutionFromAPIGatewayGetScene"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.get_scene.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.catalog.execution_arn}/*/*"
}