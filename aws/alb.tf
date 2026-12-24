# ---------- 로드 밸런서 문지기: 내 IP만 들어오고, 앱 서버의 30080으로만 나간다 ----------
resource "aws_security_group" "lb" {
  name        = "orders-lb"
  description = "Orders load balancer"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "orders-lb" }
}

resource "aws_vpc_security_group_ingress_rule" "lb_from_me" {
  security_group_id = aws_security_group.lb.id
  cidr_ipv4         = var.my_ip
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_egress_rule" "lb_to_app" {
  security_group_id            = aws_security_group.lb.id
  referenced_security_group_id = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 30080
  to_port                      = 30080
}

# 앱 서버 쪽 문지기 명단에도 로드 밸런서를 적는다
resource "aws_vpc_security_group_ingress_rule" "app_from_lb" {
  security_group_id            = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
  referenced_security_group_id = aws_security_group.lb.id
  ip_protocol                  = "tcp"
  from_port                    = 30080
  to_port                      = 30080
}

# ---------- 로드 밸런서: 1개를 두 영역에 걸친다 ----------
resource "aws_lb" "main" {
  name               = "orders"
  load_balancer_type = "application"
  subnets            = [aws_subnet.public_a.id, aws_subnet.public_b.id]
  security_groups    = [aws_security_group.lb.id]

  # 인터넷 게이트웨이가 먼저 있어야 만들어지고, 지울 때는 로드 밸런서가 먼저 지워진다
  depends_on = [aws_internet_gateway.main]
}

# ---------- 보낼 곳: 서버 2대 가운데 앱이 대답하는 서버 ----------
resource "aws_lb_target_group" "app" {
  name                 = "orders-app"
  vpc_id               = aws_vpc.main.id
  target_type          = "instance"
  protocol             = "HTTP"
  port                 = 30080
  deregistration_delay = 30

  # 5초마다 물어보고, 두 번 연속 실패하면 빼고 두 번 연속 성공하면 넣는다
  health_check {
    path                = "/wf/api/system"
    matcher             = "200"
    interval            = 5
    timeout             = 4
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

# 서버가 새것으로 바뀌어도 자동으로 명단에 들어가게, 서버 묶음과 이어 둔다
resource "aws_autoscaling_attachment" "app" {
  autoscaling_group_name = aws_eks_node_group.app.resources[0].autoscaling_groups[0].name
  lb_target_group_arn    = aws_lb_target_group.app.arn
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  protocol          = "HTTP"
  port              = 80

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}
