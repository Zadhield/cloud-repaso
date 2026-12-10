provider "aws" {
  region = "us-east-1"
}

// VALORES DE TU CUENTA (cámbialos aquí si tu VPC, subnets, AMI o llave son otros)
locals {
  vpc_id   = "vpc-0a48c6136fa5062d1"
  ami      = "ami-0f9601fd6d013c5fe"
  key_name = "mi-primera-llave" // Nombre de tu par de llaves (para entrar por SSH)
  repo_url = "https://github.com/Zadhield/cloud-repaso.git"
  subnets = ["subnet-0db148818a794794e",
    "subnet-04f295724fd94f1b3",
    "subnet-0fac5dcc03b393f83",
    "subnet-055771166eed75b79",
    "subnet-01d81c9edd03a2b15",
  "subnet-029b49b6f73fb0ec0"]
}

// CREAR SECURITY GROUP EC2
resource "aws_security_group" "mi-sg-ec2" {
  name        = "mi-security-group-asg-ec2"
  description = "Security Group para las instancias del Auto Scaling Group"
  vpc_id      = local.vpc_id
}

// CREAR SECURITY GROUP ELB ---
resource "aws_security_group" "mi-sg-elb" {
  name        = "mi-security-group-asg-elb"
  description = "Security Group para mi load balancer de Terraform"
  vpc_id      = local.vpc_id
}

// REGLAS ENTRADA SG EC2 -------------------------------------------
// Regla de entrada HTTP (solo desde el balanceador)
resource "aws_vpc_security_group_ingress_rule" "http_ingress_ec2" {
  security_group_id            = aws_security_group.mi-sg-ec2.id
  referenced_security_group_id = aws_security_group.mi-sg-elb.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
}

// Regla SSH (necesaria para entrar a ejecutar stress-ng y sacar los logs de cloud-init)
resource "aws_vpc_security_group_ingress_rule" "ssh_ingress_ec2" {
  security_group_id = aws_security_group.mi-sg-ec2.id
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = "0.0.0.0/0"
}

// REGLAS SALIDA SG EC2 -------------------------------------------
// Regla de salida a Internet (para instalar paquetes y clonar GitHub)
resource "aws_vpc_security_group_egress_rule" "internet_egress_ec2" {
  security_group_id = aws_security_group.mi-sg-ec2.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

// REGLAS ENTRADA SG ELB -------------------------------------------
// Regla de entrada HTTP
resource "aws_vpc_security_group_ingress_rule" "http_ingress_elb" {
  security_group_id = aws_security_group.mi-sg-elb.id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

// REGLAS SALIDA SG ELB -------------------------------------------
// Regla de salida a HTTP
resource "aws_vpc_security_group_egress_rule" "http_egress_elb" {
  security_group_id            = aws_security_group.mi-sg-elb.id
  referenced_security_group_id = aws_security_group.mi-sg-ec2.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
}

// Crear ALB
resource "aws_alb" "mi-alb" {
  name = "mi-alb-asg-terraform"
  // false: Es un balanceador público, true: Es un balanceador privado
  internal           = false
  load_balancer_type = "application"
  ip_address_type    = "ipv4"
  security_groups    = [aws_security_group.mi-sg-elb.id]
  subnets            = local.subnets

  tags = {
    Name = "mi-alb-asg-terraform"
  }
}

// Crear el Target Group
resource "aws_lb_target_group" "mi-target-group" {
  name                          = "mi-target-group-asg-terraform"
  port                          = 80 // protocolo con el que se comunica con las instancias
  protocol                      = "HTTP"
  protocol_version              = "HTTP1"
  target_type                   = "instance"
  vpc_id                        = local.vpc_id // VPC donde se encuentran las instancias
  load_balancing_algorithm_type = "round_robin"
  // Health Checks
  health_check {
    //Habilitar comprobaciones de salud
    enabled = true
    // Protocolo para el health check
    protocol            = "HTTP"
    port                = 80
    path                = "/"
    interval            = 30    // Tiempo para preguntar
    timeout             = 5     // tiempo máximo de espera
    healthy_threshold   = 2     // Número de respuestas exitosas para considerarlo saludables
    unhealthy_threshold = 2     // Número de respuestas fallidas para considerar la instancia no saludable
    matcher             = "200" // Código de respuesta para declararlo como válido
  }
  tags = {
    Name = "mi-target-group-asg-terraform"
  }
}

// Crear el listener del ALB
// Es donde va a estar escuchando el balanceador
resource "aws_lb_listener" "mi-listener" {
  // Identificador arn del balanceador
  load_balancer_arn = aws_alb.mi-alb.arn
  // Puerto donde está escuchando el listener
  port     = 80
  protocol = "HTTP"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.mi-target-group.arn
  }
}

// Crear el Launch Template
// Es la "plantilla" que usa el ASG para crear cada instancia
resource "aws_launch_template" "mi-launch-template" {
  name                   = "mi-launch-template-terraform"
  image_id               = local.ami
  instance_type          = "t2.micro"
  key_name               = local.key_name
  vpc_security_group_ids = [aws_security_group.mi-sg-ec2.id]

  // En un Launch Template el user_data va en base64
  user_data = base64encode(<<-USERDATA
  #!/bin/bash

  # Instalar Apache y Git
  dnf install -y httpd git

  # Habilitar e iniciar Apache
  systemctl enable --now httpd

  # Descargar la página web desde GitHub y publicarla
  git clone ${local.repo_url} /tmp/web
  cp -r /tmp/web/* /var/www/html/

  # Declarar las variables
  IP=$(hostname -I | awk '{print $1}')
  HOSTNAME=$(hostname)

  # Reemplazar los marcadores del index.html por los valores reales de la instancia
  sed -i "s/__IP__/$IP/g; s/__HOSTNAME__/$HOSTNAME/g" /var/www/html/index.html
  USERDATA
  )

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name = "mi-instancia-asg"
    }
  }
}

// Crear el Auto Scaling Group
// Reemplaza al "count = 3" del código de clase: ahora AWS crea y reemplaza las instancias
resource "aws_autoscaling_group" "mi-asg" {
  name                = "mi-asg-terraform"
  min_size            = 2 // Mínimo
  desired_capacity    = 2 // En un escenario normal: 2 instancias
  max_size            = 3 // Máximo al que escala
  vpc_zone_identifier = local.subnets
  // Aquí se asocia el ASG al Target Group (reemplaza al aws_lb_target_group_attachment)
  target_group_arns = [aws_lb_target_group.mi-target-group.arn]
  health_check_type = "ELB"
  // Tiempo que espera antes de revisar la salud (da tiempo a que el User Data termine)
  health_check_grace_period = 300

  launch_template {
    id      = aws_launch_template.mi-launch-template.id
    version = "$Latest"
  }

  tag {
    key                 = "Name"
    value               = "mi-instancia-asg"
    propagate_at_launch = true
  }
}

// Crear la política de escalado automático
// Mantiene el promedio de CPU del grupo en 70%: si lo supera, agrega instancias (hasta 3)
resource "aws_autoscaling_policy" "mi-politica-cpu" {
  name                   = "mi-politica-cpu-70"
  autoscaling_group_name = aws_autoscaling_group.mi-asg.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = 70
  }
}

// Mostrar la URL única del balanceador al terminar el apply
output "alb_dns" {
  description = "URL unica para acceder a la pagina"
  value       = "http://${aws_alb.mi-alb.dns_name}"
}