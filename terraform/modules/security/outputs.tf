output "sg_alb" { value = aws_security_group.alb.id }
output "sg_node" { value = aws_security_group.node.id }
output "sg_db" { value = aws_security_group.db.id }
output "sg_clickhouse" { value = aws_security_group.clickhouse.id }

output "node_instance_profile" { value = var.use_lab_role ? "LabInstanceProfile" : aws_iam_instance_profile.vm["node"].name }
output "db_instance_profile" { value = var.use_lab_role ? "LabInstanceProfile" : aws_iam_instance_profile.vm["db"].name }
output "nat_instance_profile" { value = var.use_lab_role ? "LabInstanceProfile" : aws_iam_instance_profile.vm["nat"].name }

output "dlm_role_arn" {
  value = var.use_lab_role ? "arn:aws:iam::${local.account}:role/LabRole" : aws_iam_role.dlm[0].arn
}

output "ci_role_arn" { value = try(aws_iam_role.ci[0].arn, "") }

output "policy_json" {
  description = "Least-privilege policies (attach these instead of LabRole in a real account)"
  value = {
    node = jsondecode(data.aws_iam_policy_document.node.json)
    db   = jsondecode(data.aws_iam_policy_document.db.json)
    ci   = jsondecode(data.aws_iam_policy_document.ci.json)
  }
}

output "rule_table" {
  description = "Every ingress rule with its justification (report section 3)"
  value       = { for k, r in local.ingress : k => "${r.proto}/${r.port} from ${try(r.cidr, r.src)}: ${r.desc}" }
}
