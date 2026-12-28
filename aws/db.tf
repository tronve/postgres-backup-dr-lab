resource "aws_db_subnet_group" "main" {
  name       = "orders"
  subnet_ids = [aws_subnet.db_a.id, aws_subnet.db_b.id]
}

resource "aws_security_group" "db" {
  name        = "orders-db"
  description = "Orders DB"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "orders-db" }
}

resource "aws_db_instance" "main" {
  identifier     = "orders"
  engine         = "postgres"
  engine_version = "17"
  instance_class = "db.t4g.micro"

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  # 관리자 계정. 앱은 이 계정을 쓰지 않고, deploy.sh가 만드는 drimflow 계정으로 접속한다
  db_name                     = "drimflow"
  username                    = "orders_admin"
  manage_master_user_password = true

  multi_az               = true
  publicly_accessible    = false
  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]

  parameter_group_name            = aws_db_parameter_group.main.name
  enabled_cloudwatch_logs_exports = ["postgresql"]

  skip_final_snapshot = true

  depends_on = [aws_cloudwatch_log_group.db]
}
