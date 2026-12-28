# ---------- 누가 무엇을 했는지 남기는 기록 ----------
# AWS가 알아서 만들게 두면 terraform destroy 뒤에도 남는다. 그래서 여기서 먼저 만들고 하루만 보관한다.
resource "aws_cloudwatch_log_group" "cluster" {
  name              = "/aws/eks/orders/cluster"
  retention_in_days = 1
}

resource "aws_cloudwatch_log_group" "db" {
  name              = "/aws/rds/instance/orders/postgresql"
  retention_in_days = 1
}

# DB에 누가 어디서 접속했는지 기록한다
resource "aws_db_parameter_group" "main" {
  name   = "orders"
  family = "postgres17"

  parameter {
    name  = "log_connections"
    value = "1"
  }
}
