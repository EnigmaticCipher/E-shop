provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project = var.project
      Layer   = "persistent"
      Owner   = var.owner
    }
  }
}
