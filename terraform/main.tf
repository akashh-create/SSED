resource "docker_network" "taskflow" {
  name = "taskflow-terraform"
  labels {
    label = "app"
    value = "taskflow"
  }
  labels {
    label = "managed-by"
    value = "terraform"
  }
}

resource "docker_image" "postgres" {
  name         = "postgres:16-alpine"
  keep_locally = true
}

resource "docker_image" "redis" {
  name         = "redis:7-alpine"
  keep_locally = true
}

resource "docker_image" "backend" {
  name         = "${var.registry}/ssed-backend:${var.image_tag}"
  keep_locally = true
}

resource "docker_image" "frontend" {
  name         = "${var.registry}/ssed-frontend:${var.image_tag}"
  keep_locally = true
}

resource "docker_container" "postgres" {
  name  = "taskflow-terraform-postgres"
  image = docker_image.postgres.image_id
  env = [
    "POSTGRES_DB=taskflow",
    "POSTGRES_USER=taskflow",
    "POSTGRES_PASSWORD=${var.postgres_password}",
  ]
  mounts {
    target = "/docker-entrypoint-initdb.d/init.sql"
    source = abspath("${path.module}/../backend/db/init.sql")
    type   = "bind"
  }
  networks_advanced {
    name = docker_network.taskflow.name
  }
  labels {
    label = "app"
    value = "taskflow"
  }
  restart = "unless-stopped"
}

resource "docker_container" "redis" {
  name  = "taskflow-terraform-redis"
  image = docker_image.redis.image_id
  networks_advanced {
    name = docker_network.taskflow.name
  }
  labels {
    label = "app"
    value = "taskflow"
  }
  restart = "unless-stopped"
}

resource "docker_container" "backend" {
  name  = "taskflow-terraform-backend"
  image = docker_image.backend.image_id
  env = [
    "DATABASE_URL=postgres://taskflow:${var.postgres_password}@taskflow-terraform-postgres:5432/taskflow",
    "REDIS_URL=redis://taskflow-terraform-redis:6379",
    "JWT_SECRET=replace-this-with-a-long-random-local-secret",
    "PORT=3000",
  ]
  networks_advanced {
    name    = docker_network.taskflow.name
    aliases = ["backend"]
  }
  labels {
    label = "app"
    value = "taskflow"
  }
  restart = "unless-stopped"
  depends_on = [docker_container.postgres, docker_container.redis]
}

resource "docker_container" "frontend" {
  name  = "taskflow-terraform-frontend"
  image = docker_image.frontend.image_id
  ports {
    internal = 80
    external = var.host_port
  }
  networks_advanced {
    name = docker_network.taskflow.name
  }
  labels {
    label = "app"
    value = "taskflow"
  }
  restart   = "unless-stopped"
  depends_on = [docker_container.backend]
}
