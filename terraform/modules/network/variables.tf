variable "prefix" { type = string }
variable "region" { type = string }
variable "vpc_cidr" { type = string }
variable "azs" { type = list(string) }

variable "nat_instance_type" {
  type    = string
  default = "t4g.nano"
}

variable "nat_instance_profile" {
  description = "Instance profile for the NAT instance (SSM access only)"
  type        = string
}
