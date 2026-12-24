# deploy.sh가 읽는 값. 계정 번호와 DB 주소가 들어 있어 화면을 그대로 공유하지 않는다
output "cluster_name" {
  value = aws_eks_cluster.main.name
}

output "db_host" {
  value = aws_db_instance.main.address
}

output "db_admin" {
  value = aws_db_instance.main.username
}

output "db_secret_arn" {
  value = aws_db_instance.main.master_user_secret[0].secret_arn
}

output "url" {
  value = "http://${aws_lb.main.dns_name}"
}
