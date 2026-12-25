provider "aws" {
  region  = var.aws_region
  profile = var.aws_profile
}

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 4.9.0"
    }
  }

  required_version = ">= 0.14.9"

  # No remote backend
}

# terraform state file setup
# create an S3 bucket to store the state file in
resource "aws_s3_bucket" "terraform-states-storage" {
  bucket = var.terraform_backend_s3_bucket
  tags   = {
    Name = "S3 Remote Terraform States Store"
    Role = "backend"
  }
}
resource "aws_s3_bucket_versioning" "terraform-states-storage" {
  bucket = aws_s3_bucket.terraform-states-storage.id
  versioning_configuration {
    status = "Enabled"
  }
}
resource "aws_s3_bucket_public_access_block" "terraform-states-storage" {
  bucket = aws_s3_bucket.terraform-states-storage.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
resource "aws_s3_bucket_server_side_encryption_configuration" "terraform-states-storage" {
  bucket = aws_s3_bucket.terraform-states-storage.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm   = "aws:kms"
    }
  }
}
resource "aws_s3_bucket_policy" "terraform-states-storage" {
  bucket = aws_s3_bucket.terraform-states-storage.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyNonHttpsAccess"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.terraform-states-storage.arn,
          "${aws_s3_bucket.terraform-states-storage.arn}/*"
        ]
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      }
    ]
  })
}

# Access logs for the bucket above
resource "aws_s3_bucket" "terraform-states-storage-logs" { # NOSONAR: a log bucket does not log to itself
  bucket = "${aws_s3_bucket.terraform-states-storage.bucket}-logs"
}
resource "aws_s3_bucket_public_access_block" "terraform-states-storage-logs" {
  bucket = aws_s3_bucket.terraform-states-storage-logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
resource "aws_s3_bucket_versioning" "terraform-states-storage-logs" {
  bucket = aws_s3_bucket.terraform-states-storage-logs.id
  versioning_configuration {
    status = "Enabled"
  }
}
resource "aws_s3_bucket_lifecycle_configuration" "terraform-states-storage-logs" {
  bucket = aws_s3_bucket.terraform-states-storage-logs.id
  rule {
    id     = "expire-access-logs"
    status = "Enabled"
    filter {}
    expiration {
      days = 90
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }
}
data "aws_iam_policy_document" "terraform-states-storage-logs" {
  statement {
    sid       = "DenyNonHttpsAccess"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.terraform-states-storage-logs.arn, "${aws_s3_bucket.terraform-states-storage-logs.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
  statement {
    sid       = "AllowS3LogDelivery"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.terraform-states-storage-logs.arn}/*"]
    principals {
      type        = "Service"
      identifiers = ["logging.s3.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = [aws_s3_bucket.terraform-states-storage.arn]
    }
  }
}
resource "aws_s3_bucket_policy" "terraform-states-storage-logs" {
  bucket = aws_s3_bucket.terraform-states-storage-logs.id
  policy = data.aws_iam_policy_document.terraform-states-storage-logs.json
}
resource "aws_s3_bucket_logging" "terraform-states-storage" {
  bucket        = aws_s3_bucket.terraform-states-storage.id
  target_bucket = aws_s3_bucket.terraform-states-storage-logs.id
  target_prefix = "access-logs/"
}

resource "aws_dynamodb_table" "dynamodb-terraform-state-lock" {
  name           = "ggcanary-state-lock"
  hash_key       = "LockID"
  read_capacity  = 1
  write_capacity = 1

  attribute {
    name = "LockID"
    type = "S"
  }

  tags = {
    Name = "DynamoDB Terraform States Lock Table"
    Role = "locking"
  }

  server_side_encryption {
    enabled = true
  }

  point_in_time_recovery {
    enabled = true
  }
}
