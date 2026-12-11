data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-6.1-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

resource "random_id" "bucket_suffix" {
  byte_length = 4
}

resource "aws_s3_bucket" "receipts" {
  bucket        = "${var.project_prefix}-receipts-${random_id.bucket_suffix.hex}"
  force_destroy = true

  tags = {
    Name = "${var.project_prefix}-receipts"
  }
}

resource "aws_security_group" "shop_sg" {
  name        = "${var.project_prefix}-shop-sg"
  description = "Allow HTTP 8080 from internet and SSH 22 from user IP"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "Shop public API"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "SSH from user IP only"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.my_ip_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_prefix}-shop-sg"
  }
}

resource "aws_security_group" "services_sg" {
  name        = "${var.project_prefix}-services-sg"
  description = "Allow 8081/8082 only from Shop SG and SSH from user IP"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description     = "Warehouse port from Shop SG"
    from_port       = 8081
    to_port         = 8081
    protocol        = "tcp"
    security_groups = [aws_security_group.shop_sg.id]
  }

  ingress {
    description     = "Bank port from Shop SG"
    from_port       = 8082
    to_port         = 8082
    protocol        = "tcp"
    security_groups = [aws_security_group.shop_sg.id]
  }

  ingress {
    description = "SSH from user IP only"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.my_ip_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_prefix}-services-sg"
  }
}

resource "aws_security_group" "rds_sg" {
  name        = "${var.project_prefix}-rds-sg"
  description = "Allow MySQL 3306 only from Shop and Services SGs"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description     = "MySQL from Shop SG"
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.shop_sg.id]
  }

  ingress {
    description     = "MySQL from Warehouse/Bank SG"
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.services_sg.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_prefix}-rds-sg"
  }
}

resource "aws_db_subnet_group" "rds_subnets" {
  name       = "${var.project_prefix}-rds-subnets"
  subnet_ids = data.aws_subnets.default.ids

  tags = {
    Name = "${var.project_prefix}-rds-subnets"
  }
}

resource "aws_db_instance" "main" {
  identifier             = "${var.project_prefix}-db"
  engine                 = "mysql"
  engine_version         = "8.0"
  instance_class         = "db.t3.micro"
  allocated_storage      = 20
  storage_type           = "gp3"
  db_name                = "shop"
  username               = var.db_username
  password               = var.db_password
  db_subnet_group_name   = aws_db_subnet_group.rds_subnets.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  multi_az               = false
  publicly_accessible    = false
  skip_final_snapshot    = true

  tags = {
    Name = "${var.project_prefix}-rds"
  }
}

resource "aws_instance" "warehouse" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = "t3.micro"
  subnet_id              = data.aws_subnets.default.ids[0]
  vpc_security_group_ids = [aws_security_group.services_sg.id]
  iam_instance_profile   = "LabInstanceProfile"

  user_data = <<-EOF
    #!/bin/bash
    set -euxo pipefail
    dnf update -y
    dnf install -y python3 python3-pip git

    mkdir -p /opt/app
    git clone -b ${var.repo_branch} ${var.repo_url} /opt/app/repo

    python3 -m venv /opt/app/venv
    /opt/app/venv/bin/pip install --upgrade pip
    /opt/app/venv/bin/pip install -r /opt/app/repo/requirements.txt

    cat <<ENVFILE > /etc/warehouse.env
    WAREHOUSE_PORT=8081
    DB_HOST=${aws_db_instance.main.address}
    DB_PORT=3306
    WAREHOUSE_DB_NAME=warehouse
    DB_USER=${var.db_username}
    DB_PASSWORD=${var.db_password}
    ENVFILE

    cat <<SERVICE > /etc/systemd/system/warehouse.service
    [Unit]
    Description=Warehouse 2PC Service
    After=network.target

    [Service]
    Type=simple
    EnvironmentFile=/etc/warehouse.env
    WorkingDirectory=/opt/app/repo/services/warehouse
    ExecStart=/opt/app/venv/bin/uvicorn main:app --host 0.0.0.0 --port 8081
    Restart=always
    RestartSec=3

    [Install]
    WantedBy=multi-user.target
    SERVICE

    systemctl daemon-reload
    systemctl enable warehouse.service
    systemctl start warehouse.service
  EOF

  depends_on = [aws_db_instance.main]

  tags = {
    Name = "${var.project_prefix}-warehouse"
  }
}

resource "aws_instance" "bank" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = "t3.micro"
  subnet_id              = data.aws_subnets.default.ids[0]
  vpc_security_group_ids = [aws_security_group.services_sg.id]
  iam_instance_profile   = "LabInstanceProfile"

  user_data = <<-EOF
    #!/bin/bash
    set -euxo pipefail
    dnf update -y
    dnf install -y python3 python3-pip git

    mkdir -p /opt/app
    git clone -b ${var.repo_branch} ${var.repo_url} /opt/app/repo

    python3 -m venv /opt/app/venv
    /opt/app/venv/bin/pip install --upgrade pip
    /opt/app/venv/bin/pip install -r /opt/app/repo/requirements.txt

    cat <<ENVFILE > /etc/bank.env
    BANK_PORT=8082
    DB_HOST=${aws_db_instance.main.address}
    DB_PORT=3306
    BANK_DB_NAME=bank
    DB_USER=${var.db_username}
    DB_PASSWORD=${var.db_password}
    ENVFILE

    cat <<SERVICE > /etc/systemd/system/bank.service
    [Unit]
    Description=Bank 2PC Service
    After=network.target

    [Service]
    Type=simple
    EnvironmentFile=/etc/bank.env
    WorkingDirectory=/opt/app/repo/services/bank
    ExecStart=/opt/app/venv/bin/uvicorn main:app --host 0.0.0.0 --port 8082
    Restart=always
    RestartSec=3

    [Install]
    WantedBy=multi-user.target
    SERVICE

    systemctl daemon-reload
    systemctl enable bank.service
    systemctl start bank.service
  EOF

  depends_on = [aws_db_instance.main]

  tags = {
    Name = "${var.project_prefix}-bank"
  }
}

resource "aws_instance" "shop" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = "t3.micro"
  subnet_id              = data.aws_subnets.default.ids[0]
  vpc_security_group_ids = [aws_security_group.shop_sg.id]
  iam_instance_profile   = "LabInstanceProfile"

  user_data = <<-EOF
    #!/bin/bash
    set -euxo pipefail
    dnf update -y
    dnf install -y python3 python3-pip git

    mkdir -p /opt/app
    git clone -b ${var.repo_branch} ${var.repo_url} /opt/app/repo

    python3 -m venv /opt/app/venv
    /opt/app/venv/bin/pip install --upgrade pip
    /opt/app/venv/bin/pip install -r /opt/app/repo/requirements.txt

    cat <<ENVFILE > /etc/shop.env
    SHOP_PORT=8080
    DB_HOST=${aws_db_instance.main.address}
    DB_PORT=3306
    SHOP_DB_NAME=shop
    DB_USER=${var.db_username}
    DB_PASSWORD=${var.db_password}
    WAREHOUSE_URL=http://${aws_instance.warehouse.private_ip}:8081
    BANK_URL=http://${aws_instance.bank.private_ip}:8082
    S3_BUCKET=${aws_s3_bucket.receipts.bucket}
    AWS_REGION=${var.aws_region}
    DECISION_DELAY=${var.decision_delay}
    RETRY_INTERVAL_SEC=5
    HTTP_TIMEOUT_SEC=3.0
    ENVFILE

    cat <<SERVICE > /etc/systemd/system/shop.service
    [Unit]
    Description=Shop 2PC Coordinator Service
    After=network.target

    [Service]
    Type=simple
    EnvironmentFile=/etc/shop.env
    WorkingDirectory=/opt/app/repo/services/shop
    ExecStart=/opt/app/venv/bin/uvicorn main:app --host 0.0.0.0 --port 8080
    Restart=always
    RestartSec=3

    [Install]
    WantedBy=multi-user.target
    SERVICE

    systemctl daemon-reload
    systemctl enable shop.service
    systemctl start shop.service
  EOF

  depends_on = [
    aws_db_instance.main,
    aws_instance.warehouse,
    aws_instance.bank,
    aws_s3_bucket.receipts,
  ]

  tags = {
    Name = "${var.project_prefix}-shop"
  }
}