resource "aws_s3_bucket" "incidents" {
  bucket        = "${var.project}-incidents-${data.aws_caller_identity.current.account_id}"
  force_destroy = true

  tags = {
    Name = "${var.project}-incidents"
  }
}

resource "aws_s3_bucket_public_access_block" "incidents" {
  bucket = aws_s3_bucket.incidents.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "incidents" {
  bucket = aws_s3_bucket.incidents.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "incidents" {
  bucket = aws_s3_bucket.incidents.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "incidents" {
  count = var.incident_bucket_expiration_days > 0 ? 1 : 0

  bucket = aws_s3_bucket.incidents.id

  rule {
    id     = "expire-incident-json"
    status = "Enabled"

    filter {
      prefix = "incidents/"
    }

    expiration {
      days = var.incident_bucket_expiration_days
    }
  }
}
