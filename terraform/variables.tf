variable "registry" {
  description = "Registry hostname used to resolve the published TaskFlow images."
  type        = string
  default     = "localhost:5000"
}

variable "image_tag" {
  description = "Version tag used for both application images."
  type        = string
  default     = "1.0.0"
}

variable "host_port" {
  description = "Host port for the frontend reverse proxy."
  type        = number
  default     = 8080
}

variable "postgres_password" {
  description = "Local development PostgreSQL password."
  type        = string
  sensitive   = true
  default     = "change-me-locally"
}
