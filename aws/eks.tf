variable "my_ip" {
  description = "클러스터와 로드 밸런서에 들어올 수 있는 내 IP. 예: 1.2.3.4/32"
  type        = string
}

# ---------- 권한: 클러스터와 서버가 AWS에서 할 수 있는 일 ----------
resource "aws_iam_role" "cluster" {
  name = "orders-eks-cluster"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "eks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "cluster" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

resource "aws_iam_role" "node" {
  name = "orders-eks-node"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each = toset([
    "AmazonEKSWorkerNodePolicy",
    "AmazonEKS_CNI_Policy",
    "AmazonEC2ContainerRegistryPullOnly",
  ])

  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/${each.value}"
}

# ---------- 클러스터 ----------
resource "aws_eks_cluster" "main" {
  name     = "orders"
  version  = "1.37"
  role_arn = aws_iam_role.cluster.arn

  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = true
  }

  vpc_config {
    subnet_ids              = [aws_subnet.app_a.id, aws_subnet.app_b.id]
    endpoint_public_access  = true
    public_access_cidrs     = [var.my_ip]
    endpoint_private_access = true
  }

  upgrade_policy {
    support_type = "STANDARD"
  }

  # 클러스터에 들어온 모든 명령의 기록(누가, 무엇을, 허락됐는지)
  enabled_cluster_log_types = ["audit"]

  depends_on = [
    aws_cloudwatch_log_group.cluster,
    aws_iam_role_policy_attachment.cluster,
  ]
}

# 네트워크 규칙(NetworkPolicy)을 실제로 지키게 한다. EKS는 이 설정을 켜지 않으면 규칙을 받아만 두고 막지 않는다
resource "aws_eks_addon" "vpc_cni" {
  cluster_name = aws_eks_cluster.main.name
  addon_name   = "vpc-cni"
  configuration_values = jsonencode({
    enableNetworkPolicy = "true"
    nodeAgent           = { enablePolicyEventLogs = "true" } # 막은 접속을 서버의 로그에 남긴다
  })
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"
}

# ---------- 앱 서버 2대 ----------
resource "aws_eks_node_group" "app" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "app"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = [aws_subnet.app_a.id, aws_subnet.app_b.id]
  instance_types  = ["t4g.medium"]
  ami_type        = "AL2023_ARM_64_STANDARD"

  scaling_config {
    min_size     = 2
    desired_size = 2
    max_size     = 2
  }

  depends_on = [
    aws_eks_addon.vpc_cni,
    aws_iam_role_policy_attachment.node,
    aws_route_table_association.app_a,
    aws_route_table_association.app_b,
  ]
}

# 클러스터 안의 주소 안내(CoreDNS) 2개를 반드시 서로 다른 서버에 둔다. EKS가 처음 넣어 주는 설정은 "되도록 다르게"라서,
# 먼저 켜진 서버 한 대에 둘 다 놓일 수 있다. 그 서버가 꺼지면 새로 켜진 앱도 DB의 주소를 찾지 못해 계속 죽는다 (drills/20261228-103854-aws-node.log)
resource "aws_eks_addon" "coredns" {
  cluster_name = aws_eks_cluster.main.name
  addon_name   = "coredns"

  configuration_values = jsonencode({
    affinity = {
      podAntiAffinity = {
        requiredDuringSchedulingIgnoredDuringExecution = [{
          labelSelector = { matchLabels = { "k8s-app" = "kube-dns" } }
          topologyKey   = "kubernetes.io/hostname"
        }]
        # 서버가 다르면 되도록 가용 영역도 다르게
        preferredDuringSchedulingIgnoredDuringExecution = [{
          weight = 100
          podAffinityTerm = {
            labelSelector = { matchLabels = { "k8s-app" = "kube-dns" } }
            topologyKey   = "topology.kubernetes.io/zone"
          }
        }]
      }
    }
    # 꺼진 서버에 있던 것은 30초 뒤에 다른 서버로 옮긴다 (기본값 300초). 나머지 두 줄은 원래 있던 설정이다
    tolerations = [
      { key = "node.kubernetes.io/not-ready", operator = "Exists", effect = "NoExecute", tolerationSeconds = 30 },
      { key = "node.kubernetes.io/unreachable", operator = "Exists", effect = "NoExecute", tolerationSeconds = 30 },
      { key = "CriticalAddonsOnly", operator = "Exists" },
      { key = "node-role.kubernetes.io/control-plane", effect = "NoSchedule" },
    ]
  })
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  depends_on = [aws_eks_node_group.app]
}

# ---------- DB 문지기 명단: 앱 서버만 ----------
resource "aws_vpc_security_group_ingress_rule" "db_from_app" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}
