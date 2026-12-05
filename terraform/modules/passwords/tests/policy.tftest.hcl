# CI password-policy test (variant ci-dias-abris-5261: min length 15, symbol required).
# Runs with the random provider only:  terraform -chdir=terraform/modules/passwords test

variables {
  names          = ["admin", "app_rw", "app_ro", "repl", "backup", "exporter", "ch_analytics", "secret_key", "k3s_token", "grafana_admin"]
  min_length     = 15
  require_symbol = true
}

run "every_password_meets_the_variant_policy" {
  command = apply

  assert {
    condition     = alltrue([for p in values(output.values) : length(p) >= var.min_length])
    error_message = "a generated password is shorter than password_min_length"
  }
  assert {
    condition     = alltrue([for p in values(output.values) : can(regex("[!#%*+=?^_~-]", p))])
    error_message = "a generated password has no symbol"
  }
  assert {
    condition     = alltrue([for p in values(output.values) : can(regex("[A-Z]", p)) && can(regex("[a-z]", p)) && can(regex("[0-9]", p))])
    error_message = "a generated password lacks upper/lower/digit"
  }
  assert {
    condition     = alltrue([for p in values(output.values) : !can(regex("['\"\\\\$`@:/ ]", p))])
    error_message = "a generated password contains a character that breaks shell/SQL/URL quoting"
  }
}
