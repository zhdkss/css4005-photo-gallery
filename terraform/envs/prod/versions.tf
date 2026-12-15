terraform {
  required_version = ">= 1.10.0" # S3 native state locking (use_lockfile)

  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 6.0" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
    tls    = { source = "hashicorp/tls", version = "~> 4.0" }
  }

  # Remote state in a private, versioned, encrypted bucket created by
  # terraform/bootstrap. The state contains generated passwords, so it is never
  # committed and the bucket is reachable only with the operator's credentials.
  backend "s3" {
    bucket       = "ci-dias-abris-5261-state"
    key          = "prod/terraform.tfstate"
    region       = "ap-southeast-2"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project   = var.prefix
      ManagedBy = "terraform"
      Theme     = var.app_name
    }
  }
}

# Same account and region, no default tags: for the DLM policy only
# (AWS Academy Learner Lab denies dlm:TagResource).
provider "aws" {
  alias  = "untagged"
  region = var.region
}
