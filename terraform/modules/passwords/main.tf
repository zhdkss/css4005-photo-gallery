# Generates every password of the platform with the variant's policy.
# Kept free of cloud resources so `terraform test` can prove the policy in CI
# without AWS credentials (see tests/policy.tftest.hcl).

terraform {
  required_providers {
    random = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

variable "names" {
  type = list(string)
}

variable "min_length" {
  description = "Variant password_min_length"
  type        = number
}

variable "require_symbol" {
  description = "Variant password_require_symbol"
  type        = bool
}

locals {
  # Symbols that are safe inside shell single quotes, SQL literals and my.cnf;
  # the app URL-encodes DB_PASSWORD and we URL-encode the ClickHouse URL.
  symbols = "!#%*+-=?^_~"
  length  = max(24, var.min_length)
}

resource "random_password" "this" {
  for_each         = toset(var.names)
  length           = local.length
  special          = var.require_symbol
  override_special = local.symbols
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = var.require_symbol ? 2 : 0
}

output "values" {
  value     = { for k, p in random_password.this : k => p.result }
  sensitive = true
}

output "symbols" { value = local.symbols }
output "length" { value = local.length }
