output "primary_instance_id" { value = aws_instance.mysql["primary"].id }
output "replica_instance_id" { value = aws_instance.mysql["replica"].id }
output "clickhouse_instance_id" { value = try(aws_instance.clickhouse[0].id, "") }
output "data_volume_ids" { value = { for k, v in aws_ebs_volume.mysql_data : k => v.id } }
output "dlm_policy_id" { value = try(aws_dlm_lifecycle_policy.mysql[0].id, "none (VM snapshot timer)") }
