# ---------- A 영역 ----------
resource "aws_eip" "nat_a" {
  domain = "vpc"

  tags = { Name = "nat-a" }
}

resource "aws_nat_gateway" "a" {
  allocation_id = aws_eip.nat_a.id
  subnet_id     = aws_subnet.public_a.id

  tags       = { Name = "nat-a" }
  depends_on = [aws_internet_gateway.main]
}

resource "aws_route_table" "app_a" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.a.id
  }

  tags = { Name = "app-a" }
}

resource "aws_route_table_association" "app_a" {
  subnet_id      = aws_subnet.app_a.id
  route_table_id = aws_route_table.app_a.id
}

# ---------- B 영역 ----------
resource "aws_eip" "nat_b" {
  domain = "vpc"

  tags = { Name = "nat-b" }
}

resource "aws_nat_gateway" "b" {
  allocation_id = aws_eip.nat_b.id
  subnet_id     = aws_subnet.public_b.id

  tags       = { Name = "nat-b" }
  depends_on = [aws_internet_gateway.main]
}

resource "aws_route_table" "app_b" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.b.id
  }

  tags = { Name = "app-b" }
}

resource "aws_route_table_association" "app_b" {
  subnet_id      = aws_subnet.app_b.id
  route_table_id = aws_route_table.app_b.id
}