output "vpc_id" { value = aws_vpc.this.id }
output "vpc_cidr" { value = aws_vpc.this.cidr_block }

output "public_subnet_ids" { value = [for i in range(length(var.azs)) : aws_subnet.this["public-${i}"].id] }
output "app_subnet_ids" { value = [for i in range(length(var.azs)) : aws_subnet.this["app-${i}"].id] }
output "db_subnet_ids" { value = [for i in range(length(var.azs)) : aws_subnet.this["db-${i}"].id] }

output "app_subnet_cidrs" { value = local.app_cidrs }
output "db_subnet_cidrs" { value = local.db_cidrs }

output "subnet_plan" {
  description = "tier / AZ / CIDR table for the report"
  value       = { for k, s in local.subnets : aws_subnet.this[k].tags.Name => "${s.az} ${s.cidr}" }
}

output "nat_instance_id" { value = aws_instance.nat.id }
output "private_route_ready" {
  description = "Depend on this so private VMs boot only after their default route exists"
  value       = aws_route.private_default.id
}
