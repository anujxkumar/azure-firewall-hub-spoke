variable "subscription_id" {
  type = string
}

variable "location" {
  type    = string
  default = "eastus"
}

variable "tier" {
  type    = string
  default = "Standard" # Standard or Premium (policy tier must match)
}

variable "hub_prefix" {
  type    = string
  default = "10.0.0.0/16"
}

variable "firewall_subnet_prefix" {
  type    = string
  default = "10.0.1.0/26"
}

variable "spokes" {
  description = "Spoke VNets to create and peer: name => { prefix, subnet_prefix }"
  type = map(object({
    prefix        = string
    subnet_prefix = string
  }))
  default = {
    app  = { prefix = "10.1.0.0/16", subnet_prefix = "10.1.1.0/24" }
    data = { prefix = "10.2.0.0/16", subnet_prefix = "10.2.1.0/24" }
  }
}

variable "onprem_prefixes" {
  type    = list(string)
  default = ["10.10.0.0/16"]
}
