terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }
}

provider "aws" {
  profile = "deploy"
  region  = "ap-northeast-2"
  default_tags {
    tags = { project = "aws_project" }
  }
}

resource "aws_ecr_repository" "app" {
  name                 = "drimflow-demo"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}

output "repository_url" {
  value = aws_ecr_repository.app.repository_url
}