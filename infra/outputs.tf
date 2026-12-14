output "shop_public_ip" {
  description = "Public IP of Shop EC2 instance"
  value       = aws_instance.shop.public_ip
}

output "shop_api_url" {
  description = "Base URL of Shop API"
  value       = "http://${aws_instance.shop.public_ip}:8080"
}

output "warehouse_private_ip" {
  description = "Private IP of Warehouse EC2 instance"
  value       = aws_instance.warehouse.private_ip
}

output "bank_private_ip" {
  description = "Private IP of Bank EC2 instance"
  value       = aws_instance.bank.private_ip
}

output "rds_endpoint" {
  description = "RDS MySQL endpoint"
  value       = aws_db_instance.main.address
}

output "s3_receipts_bucket" {
  description = "S3 bucket name for receipts"
  value       = "lab6-shop-receipts-2b95507e"
}