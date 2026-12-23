# 백업 사본을 둘 다른 장소: AWS S3 저장소 하나와, 거기에 올리기만 할 수 있는 계정 하나.
# 사용법 (이 폴더에서): terraform init, terraform plan, terraform apply
#
# 올라가는 것은 backup1에서 이미 암호화한 파일이다. 푸는 키는 AWS에도 backup1에도 없다.
# 액세스 키는 여기서 만들지 않는다. Terraform으로 만들면 상태 파일(terraform.tfstate)에 값이 남기 때문이다 (files/make-offsite-key가 만든다).

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }
}

variable "profile" {
  description = "Mac의 AWS 로그인 이름 (aws login --profile lab)"
  type        = string
  default     = "lab"
}

variable "region" {
  description = "사본을 둘 지역 (서울)"
  type        = string
  default     = "ap-northeast-2"
}

variable "keep_days" {
  description = "사본을 며칠 보관할지. backup1은 아직 쓰는 파일을 30일마다 다시 올리므로 쓰는 파일은 지워지지 않는다"
  type        = number
  default     = 90
}

variable "keep_overwritten_days" {
  description = "덮어썼거나 지워진 옛 버전을 며칠 더 보관할지"
  type        = number
  default     = 30
}

provider "aws" {
  profile = var.profile
  region  = var.region
  default_tags {
    tags = { project = "postgres-backup-dr-lab" }
  }
}

# ---------------------------------------------------------------- 저장소
resource "aws_s3_bucket" "offsite" {
  bucket_prefix = "pg-backup-offsite-"

  lifecycle {
    prevent_destroy = true # terraform destroy로 백업까지 지우지 않게
  }
}

resource "aws_s3_bucket_public_access_block" "offsite" {
  bucket                  = aws_s3_bucket.offsite.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# 같은 이름으로 덮어써도 옛 버전이 남는다. backup1의 키가 새어 나가 사본을 엉터리로 덮어써도 되돌릴 수 있다.
resource "aws_s3_bucket_versioning" "offsite" {
  bucket = aws_s3_bucket.offsite.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "offsite" {
  bucket     = aws_s3_bucket.offsite.id
  depends_on = [aws_s3_bucket_versioning.offsite]

  rule {
    id     = "expire-old-copies"
    status = "Enabled"
    filter {}
    expiration {
      days = var.keep_days
    }
    noncurrent_version_expiration {
      noncurrent_days = var.keep_overwritten_days
    }
  }

  rule {
    id     = "clean-delete-markers"
    status = "Enabled"
    filter {}
    expiration {
      expired_object_delete_marker = true
    }
  }
}

# 암호화하지 않은 연결(http)로는 누구도 쓰거나 읽지 못한다
data "aws_iam_policy_document" "tls_only" {
  statement {
    sid       = "DenyPlainHttp"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.offsite.arn, "${aws_s3_bucket.offsite.arn}/*"]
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
}

resource "aws_s3_bucket_policy" "offsite" {
  bucket     = aws_s3_bucket.offsite.id
  policy     = data.aws_iam_policy_document.tls_only.json
  depends_on = [aws_s3_bucket_public_access_block.offsite]
}

# ---------------------------------------------------------------- 올리기 전용 계정
# backup1이 침해돼 이 계정의 키를 빼앗겨도 사본의 목록을 보거나, 내려받거나, 지울 수 없다.
resource "aws_iam_user" "uploader" {
  name = "pg-backup-offsite-uploader"
}

data "aws_iam_policy_document" "put_only" {
  statement {
    sid       = "PutOnly"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.offsite.arn}/*"]
  }
}

resource "aws_iam_user_policy" "uploader" {
  name   = "put-only"
  user   = aws_iam_user.uploader.name
  policy = data.aws_iam_policy_document.put_only.json
}

output "bucket" {
  value = aws_s3_bucket.offsite.bucket
}

output "region" {
  value = var.region
}

output "uploader" {
  value = aws_iam_user.uploader.name
}
