# TaskFlow: DevOps Labs (Localhost)

TaskFlow is a small React + Nginx frontend backed by an Express API, PostgreSQL, and Redis. The repository includes runnable configurations for the six SSED DevOps labs. Run commands from this directory.

## Local application (Lab 1)

Requirements: Docker Engine/Desktop with Compose v2, Node.js 20+, and `curl`.

```sh
cp .env.example .env
# Replace local passwords/secrets in .env before using this beyond a disposable lab.
docker compose up -d --build
docker compose ps
docker compose exec frontend nginx -t
docker compose exec -T frontend nginx -s reload
curl -fsS http://127.0.0.1/health
curl -fsS http://127.0.0.1/api/tasks
```

The frontend Nginx container is the only published application service (host port 80). It proxies `/api/`, `/health`, and `/metrics` to `backend:3000`; PostgreSQL and Redis are available only on the user-defined `app-net` bridge. PostgreSQL loads `backend/db/init.sql` on first initialization. Validate Nginx after configuration changes and reload it gracefully with the commands above. To rebuild with another frontend version label, set `APP_VERSION` before building. To stop the stack, run `docker compose down`; add `-v` only when intentionally deleting database data.

If port 80 is occupied, change the frontend mapping in `docker-compose.yml` and set `NGINX_URL` in `verify.env` to the new host port. For Linux with a local registry, configure Docker's insecure registry list before starting the registry; Docker Desktop has the equivalent setting under Docker Engine. Do not expose the backend/database/cache ports on the host.

## Lab 2: publish and deploy to a VM

Start a local OCI registry on port 5000 and configure the local Docker daemon and target VM to trust its reachable address:

```sh
docker run -d --restart unless-stopped -p 5000:5000 --name local-registry registry:2
docker build -t localhost:5000/ssed-backend:1.0.0 ./backend
docker build --build-arg APP_VERSION=1.0.0 -t localhost:5000/ssed-frontend:1.0.0 ./frontend
docker push localhost:5000/ssed-backend:1.0.0
docker push localhost:5000/ssed-frontend:1.0.0
```

Create an Ubuntu VM with Docker and Compose installed. Allow SSH and TCP/80 in its firewall; do not publish ports 3000, 5432, or 6379:

```sh
sudo ufw allow OpenSSH
sudo ufw allow 80/tcp
sudo ufw enable
```

Copy `deploy/vm/` to the VM and create an untracked `vm.env` alongside its Compose file containing:

```dotenv
REGISTRY_HOST=<host-address-reachable-from-the-VM>:5000
IMAGE_TAG=1.0.0
POSTGRES_PASSWORD=<local-strong-password>
JWT_SECRET=<local-long-random-secret>
```

The VM must be configured for an insecure local registry if using plain HTTP. From the VM, run `docker compose --env-file vm.env -f docker-compose.yml pull` and `docker compose --env-file vm.env -f docker-compose.yml up -d`. Only the frontend publishes port 80. In the root `verify.env`, set `VM_PUBLIC_IP`, `VM_SSH_USER`, and `VM_SSH_KEY` (use an absolute key path).

## Lab 3: Terraform

The Docker provider configuration in `terraform/` pulls the two versioned app images, creates a labelled network and app containers, and publishes only the frontend. The referenced application images must already be present in the selected registry. Review the plan before applying:

```sh
terraform -chdir=terraform fmt -recursive
terraform -chdir=terraform init
terraform -chdir=terraform validate
terraform -chdir=terraform plan
terraform -chdir=terraform apply
terraform -chdir=terraform output
terraform -chdir=terraform state list
terraform -chdir=terraform plan -detailed-exitcode
```

To finish the lab by destroying provisioned resources and recording the output:

```sh
terraform -chdir=terraform destroy 2>&1 | tee terraform/destroy.log
```

Set `TF_EXPECT_DESTROYED=true` in `verify.env` after teardown. Terraform state and its working directory are excluded from Git; never commit state or local secrets.

## Lab 4: Kubernetes

Build and publish/load both application tags before applying the manifests. For Minikube, for example:

```sh
minikube start --driver=docker
minikube image load localhost:5000/ssed-frontend:1.0.0
minikube image load localhost:5000/ssed-backend:1.0.0
kubectl apply -f ./k8s
kubectl rollout status deployment/ssed-frontend
kubectl get pods,services
kubectl delete pod "$(kubectl get pod -l app=ssed-frontend -o jsonpath='{.items[0].metadata.name}')"
kubectl port-forward service/ssed-frontend-svc 8081:80
```

The frontend has three replicas and a NodePort on 30080. The backend, PostgreSQL, and Redis use internal ClusterIP Services. The sample PostgreSQL Deployment uses `emptyDir` for lab simplicity; data is lost when that Pod is replaced.

## Lab 5: Helm

The chart is `helm/ssed-makeup`. Its frontend repository, tag, replica count, and Service port are configurable through the required `image.tag`, `replicaCount`, and `service.port` values. Build/push/load frontend tags `1.0.0` and `2.0.0` in the cluster before the release lifecycle:

```sh
helm lint --strict ./helm/ssed-makeup
helm install ssed-release ./helm/ssed-makeup --set image.tag=1.0.0
helm history ssed-release
helm upgrade ssed-release ./helm/ssed-makeup --set image.tag=2.0.0
helm rollback ssed-release 1
helm history ssed-release
helm uninstall ssed-release
```

A rollback records a new revision (revision 3 in this sequence); it does not overwrite revision 1. `./verify.sh --suite lab5 --allow-destructive` runs the same lifecycle in a disposable namespace and removes the release afterward. Only use the destructive option when the cluster and temporary namespace are available.

## Lab 6: Prometheus and Grafana

Start the application first so the shared `app-net` network exists, then launch the monitoring stack:

```sh
docker compose -f monitoring/docker-compose.yml up -d
```

Open Prometheus at <http://127.0.0.1:9090> and Grafana at <http://127.0.0.1:3000> (default lab credentials `admin` / `admin`; change them locally as appropriate). Prometheus scrapes its own endpoint, the TaskFlow API, cAdvisor, and node-exporter. Grafana provisions Prometheus plus the `TaskFlow Overview` dashboard automatically. The alerts include p95 latency, backend availability, and HTTP 5xx rate. Generate API traffic with a load tool and inspect the dashboard and Prometheus `/api/v1/alerts` endpoint. Set `REQUIRE_FIRING_ALERT=true` only when you have caused an alert to become pending or firing.

Prometheus's Graph page starts with an empty query; enter a PromQL expression and select **Execute** to see data. For example, use `up` to see scrape health, `histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket[5m])))` for API p95 latency, or `sum(rate(http_requests_total[5m]))` for request throughput. Choose the **Graph** tab to see a time series. A zero HTTP 5xx rate is displayed as `0` in the dashboard rather than an empty panel.

Node-exporter and cAdvisor require Docker host access and may expose incomplete host-level metrics under Docker Desktop. The sample cAdvisor metrics identify containers with an `id` label, so the dashboard filters container CPU and memory series using `id="/docker/..."`. If you change ports or Grafana credentials, update `verify.env`.

## Verification

The configurable checker supports a lab suite or all suites and emits optional JSON/JUnit reports:

```sh
chmod +x verify.sh
./verify.sh -c verify.env --suite lab1 -v
./verify.sh -c verify.env --suite all --allow-destructive --strict --json report.json --junit junit.xml
```

Checks that require Docker, a configured VM, Terraform, Kubernetes, Helm, or a running monitoring stack are skipped when the corresponding prerequisite is unavailable. `--allow-destructive` only enables the temporary Helm lifecycle; the Kubernetes Pod replacement exercise is not automated. Capture terminal/browser screenshots yourself as required by the course, and keep `.env`, VM credentials, registry credentials, and screenshots containing secrets out of Git.

## Written answers

### Lab 1

**Why use a user-defined bridge network?** It provides project-scoped DNS by Compose service name, isolates the application's traffic from unrelated containers, and lets services communicate without hard-coded addresses. The default bridge does not provide the same automatic service-name discovery.

**How does Nginx reverse-proxy the app, and why forward headers?** Nginx accepts browser requests, serves the static React build, and forwards API/health requests to `backend:3000`. `Host` preserves the requested host, `X-Real-IP` and `X-Forwarded-For` preserve client address information across the proxy, and `X-Forwarded-Proto` reports the original scheme. The backend can then log and make URL/security decisions using the original request context.

### Lab 2

**Image-to-VM path:** build and tag the frontend/backend images; push them to an accessible registry; configure the VM's registry trust and network access; pull the exact tags on the VM; start PostgreSQL and Redis privately with the supplied connection settings; start the frontend on port 80; and verify the site from the host using the VM address. Keep database/cache/API ports unpublished and limit firewall ingress to SSH and HTTP.

### Lab 3

**How do Terraform, providers, and state work?** Terraform configuration declares the desired resources. A provider translates those resource declarations into operations for an API such as Docker. The state file maps declared resources to real objects and stores attributes Terraform needs to calculate changes; protect it because it may contain sensitive values.

**Lifecycle:** `init` initializes the working directory and installs providers; `plan` compares configuration/state with observed infrastructure and previews changes; `apply` executes the approved plan and updates state; `destroy` plans and removes the managed resources.

### Lab 4

**Manifest fields:** `apiVersion` selects the Kubernetes API version; `kind` identifies the resource type; `metadata` names and labels the object; `spec` describes the desired state. `replicas` is the desired Pod count; `selector` matches the Pods a controller or Service manages; `template` defines the Pods a Deployment creates. A Service `type` controls how it is exposed (`ClusterIP` internally, `NodePort` on cluster nodes); `port` is the Service's listening port and `targetPort` is the destination container port.

### Lab 5

**Helm lifecycle and revisions:** `install` creates a release from rendered chart templates and records revision 1. `upgrade` applies changed values/templates as a new revision. `rollback` re-applies an older revision's configuration as a new, higher-numbered revision (revision 3 after upgrading revision 1 to revision 2 and rolling back). `uninstall` removes the release's managed Kubernetes resources and release record.

### Lab 6

**Prometheus vs Grafana:** Prometheus collects and stores time-series metrics, evaluates PromQL queries, and evaluates alert rules. Grafana queries data sources such as Prometheus and presents metrics in dashboards; it helps operators explore and compare signals.

**How do metrics, alerts, and dashboards work together?** Instrumentation and exporters expose measurements; Prometheus scrapes and stores them over time. Alert rules evaluate those series and change state when thresholds persist, enabling notification integrations. Dashboards visualize throughput, latency, errors, and resource use together so operators can correlate a slow response with traffic, failures, or saturation and investigate the affected service.
