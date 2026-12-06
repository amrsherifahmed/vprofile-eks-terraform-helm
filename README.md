# vProfile on AWS EKS — Terraform, Kubernetes & Helm Prometheus Stack

Deployment of the multi-tier **vProfile** Java web application on **Amazon EKS**.

- **Infrastructure** (VPC, EKS cluster, node group, IAM, add-ons) is provisioned with **Terraform**.
- **Application** is deployed **manually** with `kubectl` and plain Kubernetes manifests (no Helm for the app).
- **Monitoring** is installed with **Helm** using `kube-prometheus-stack` (Prometheus, Grafana, Alertmanager) plus custom alert rules.

> Based on the Senior Academy *Enterprise GKE – Manual Deployment with Helm Prometheus Stack* project, re-implemented on **AWS** instead of GCP.

---

## Architecture

```mermaid
flowchart TB
    U[End Users] -->|HTTP :80| NLB[AWS Network Load Balancer]

    subgraph AWS["AWS — us-east-1 — VPC 10.0.0.0/16"]
      NLB
      subgraph EKS["EKS Cluster: vprofile-eks (managed control plane)"]
        subgraph NS["namespace: vprofile"]
          SVC[Service: app<br/>LoadBalancer 80 → 8080] --> APP[Tomcat Deployment<br/>2–5 replicas · HPA]
          APP --> DB[(MariaDB StatefulSet<br/>:3306)]
          APP --> MC[Memcached Deployment<br/>:11211]
          APP --> MQ[RabbitMQ StatefulSet<br/>:5672]
          DB --- DBPVC[(EBS gp3 5Gi)]
          MQ --- MQPVC[(EBS gp3 2Gi)]
        end
        subgraph MON["namespace: monitoring (Helm)"]
          PROM[Prometheus] --> AM[Alertmanager]
          GRAF[Grafana] --> PROM
        end
      end
      NLB --> SVC
    end

    DEV[DevOps Engineer] -->|terraform apply| EKS
    DEV -->|kubectl apply| NS
    DEV -->|helm install| MON
```

### Application components

| Component | Kubernetes workload | Service type | Port | Replicas | Storage |
|---|---|---|---|---|---|
| Apache Tomcat (app) | Deployment | LoadBalancer (NLB) | 80 → 8080 | 2–5 (HPA) | — |
| MariaDB | StatefulSet | ClusterIP | 3306 | 1 | 5Gi EBS gp3 |
| Memcached | Deployment | ClusterIP | 11211 | 1 | — |
| RabbitMQ | StatefulSet | ClusterIP | 5672 | 1 | 2Gi EBS gp3 |

### Infrastructure (Terraform)

| Resource | Specification |
|---|---|
| Region | `us-east-1` |
| VPC | `10.0.0.0/16`, 3 AZs (`us-east-1a/b/c`) |
| Private subnets | `10.0.1.0/24`, `10.0.2.0/24`, `10.0.3.0/24` — worker nodes |
| Public subnets | `10.0.101.0/24`, `10.0.102.0/24`, `10.0.103.0/24` — load balancer |
| NAT | Single NAT Gateway (cost saving) |
| EKS | Kubernetes `1.37`, public API endpoint, creator gets cluster-admin |
| Node group | Managed, 3 × `t3.medium` (min 2 / max 4) |
| Add-ons | `vpc-cni`, `eks-pod-identity-agent`, `coredns`, `kube-proxy`, `aws-ebs-csi-driver` (IAM via Pod Identity), `metrics-server` |
| State | Remote S3 backend with native S3 locking (`use_lockfile`) |

---

## Repository structure

```
vprofile-eks/
├── backend.tf             # S3 remote state
├── versions.tf            # Terraform + provider versions
├── providers.tf           # AWS provider + default tags
├── variables.tf
├── terraform.tfvars
├── vpc.tf                 # terraform-aws-modules/vpc
├── eks.tf                 # terraform-aws-modules/eks + EBS CSI Pod Identity
├── outputs.tf
├── db/
│   └── init.sql           # vProfile database dump
├── k8s/
│   ├── namespace.yaml
│   ├── storageclass.yaml
│   ├── secret.example.yaml   # copy to secret.yaml and set real values (secret.yaml is git-ignored)
│   ├── mariadb.yaml
│   ├── memcached.yaml
│   ├── rabbitmq.yaml
│   ├── tomcat.yaml
│   └── hpa.yaml
├── monitoring/
│   ├── values.yaml        # kube-prometheus-stack Helm values
│   └── alerts.yaml        # custom PrometheusRule
└── screenshots/
```

---

## Prerequisites

- AWS account and an IAM user with admin permissions (`aws configure`)
- Terraform `>= 1.10`
- AWS CLI **v2**
- `kubectl` (within ±1 minor version of the cluster)
- Helm v3
- An S3 bucket for Terraform state (created once, outside this project):

```bash
aws s3api create-bucket --bucket <your-unique-tfstate-bucket> --region us-east-1
aws s3api put-bucket-versioning --bucket <your-unique-tfstate-bucket> \
  --versioning-configuration Status=Enabled
```

---

## Deployment

### 1. Provision the infrastructure (Terraform)

```bash
terraform init
terraform validate
terraform plan -out=tfplan
terraform apply tfplan          # ~15–20 minutes

aws eks update-kubeconfig --region us-east-1 --name vprofile-eks
kubectl get nodes               # 3 nodes Ready
kubectl get pods -n kube-system # vpc-cni, coredns, kube-proxy, ebs-csi all Running
```

### 2. Base resources

> Apply the manifests in the order shown — the namespace must exist before anything inside it.

```bash
cp k8s/secret.example.yaml k8s/secret.yaml   # edit with real passwords

kubectl apply -f k8s/namespace.yaml
kubectl apply -f k8s/storageclass.yaml
kubectl apply -f k8s/secret.yaml
kubectl create configmap db-init -n vprofile --from-file=init.sql=db/init.sql
```

### 3. Backend services

```bash
kubectl apply -f k8s/mariadb.yaml
kubectl apply -f k8s/memcached.yaml
kubectl apply -f k8s/rabbitmq.yaml
kubectl get pods,pvc -n vprofile          # pods Running, PVCs Bound
```

### 4. Application + autoscaling

```bash
kubectl apply -f k8s/tomcat.yaml
kubectl apply -f k8s/hpa.yaml
kubectl get svc app -n vprofile           # copy EXTERNAL-IP (NLB DNS)
```

Open `http://<NLB-DNS>` in a browser (allow 2–3 minutes for DNS and target health checks).

### 5. Monitoring (Helm)

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm install kps prometheus-community/kube-prometheus-stack \
  -n monitoring --create-namespace -f monitoring/values.yaml

kubectl apply -f monitoring/alerts.yaml
```

Access the UIs with port-forwarding (each command in its own terminal, kept running):

```bash
kubectl port-forward -n monitoring svc/kps-grafana 3000:80                              # Grafana
kubectl port-forward -n monitoring svc/kps-kube-prometheus-stack-prometheus 9091:9090   # Prometheus
kubectl port-forward -n monitoring svc/kps-kube-prometheus-stack-alertmanager 9093:9093 # Alertmanager
```

Useful Grafana dashboard: **Kubernetes / Compute Resources / Namespace (Pods)** → namespace `vprofile`.

---

## Key design decisions

| Decision | Reason |
|---|---|
| **StatefulSets** for MariaDB and RabbitMQ | Stable pod identity (`mariadb-0`, `rabbitmq-0`) and a dedicated persistent volume per pod. RabbitMQ stores data under its node name, so a stable hostname matters. |
| **gp3 StorageClass** with `WaitForFirstConsumer` | EBS volumes are AZ-bound; the volume is created in the same AZ as the scheduled pod. `reclaimPolicy: Delete` avoids orphaned disks. |
| **EBS CSI driver with EKS Pod Identity** | Gives only the CSI controller the IAM permissions to create/attach volumes. |
| **NLB** via Service `type: LoadBalancer` | Replaces the Nginx container from the Docker Compose version as the public entry point. |
| **Init containers** in the Tomcat pod | Wait for `mariadb:3306` and `rabbitmq:5672` before starting the app (equivalent of `depends_on`). |
| **CPU requests** on Tomcat | Required by the HPA to calculate utilisation (target 70%). |
| **Control-plane scrape targets disabled** in Helm values | EKS manages etcd, scheduler and controller-manager, so they cannot be scraped and would raise false alerts. |

---

## Custom alerts (`monitoring/alerts.yaml`)

| Alert | Condition | Severity |
|---|---|---|
| `AppHPAAtMaxReplicas` | HPA at max replicas (5) for 5 minutes | warning |
| `VprofilePodRestarting` | A vprofile pod restarts > 3 times in 10 minutes | critical |
| `VprofilePodNotReady` | A vprofile pod not Ready for 5 minutes | warning |

---

## Autoscaling test

```bash
# Generate load
kubectl run load  -n vprofile --image=busybox:1.36 --restart=Never -- \
  sh -c "while true; do wget -q -O- http://app >/dev/null; done"
kubectl run load2 -n vprofile --image=busybox:1.36 --restart=Never -- \
  sh -c "while true; do wget -q -O- http://app >/dev/null; done"

# Watch the HPA
kubectl get hpa -n vprofile -w

# Stop the load
kubectl delete pod load load2 -n vprofile
```

**Result:** CPU rose to ~149% of target, the HPA scaled Tomcat from **2 → 5** replicas, per-pod CPU settled at ~70% of request, and `AppHPAAtMaxReplicas` moved to *Pending* then *Firing*. After the load stopped, replicas scaled back to 2.

---

## Troubleshooting — real issues hit during this project

### 1. PVCs stuck in `Pending`
```
Invalid parameter key reclaimPolicy for CreateVolume
Invalid parameter key volumeBindingMode for CreateVolume
```
**Cause:** `reclaimPolicy` and `volumeBindingMode` were indented under `parameters:` in the StorageClass, so they were sent to AWS as EBS volume parameters.
**Fix:** move both to the top level of the StorageClass, delete and recreate it (StorageClasses are immutable), then delete and recreate the stuck PVCs/StatefulSets.

### 2. Tomcat pods `0/1 Running` — readiness probe returns 404
```
java.lang.NumberFormatException: For input string: "tcp://172.20.212.122:5672"
```
**Cause:** Kubernetes injects service-link environment variables into every pod, e.g. `RABBITMQ_PORT=tcp://<ClusterIP>:5672` for a Service named `rabbitmq`. Spring resolves the property `rabbitmq.port` from the environment variable `RABBITMQ_PORT`, gets a URL instead of a number, and the application context fails to start (Tomcat stays up but serves 404). Docker Compose does not create these variables, so the issue only appears on Kubernetes.
**Fix:** `enableServiceLinks: false` in the Tomcat pod spec (the app still resolves services by DNS name).

### 3. RabbitMQ refuses the `guest` user from other pods
**Cause:** by default RabbitMQ only allows `guest` from localhost.
**Fix:** `loopback_users.guest = false` in `rabbitmq.conf` (delivered as a ConfigMap).

### 4. `aws eks describe-cluster-versions` — invalid choice
**Cause:** AWS CLI v1 / outdated CLI (also breaks `aws eks get-token` for kubectl).
**Fix:** install AWS CLI v2.

---

## Screenshots

| | |
|---|---|
| Application login via NLB | ![app](screenshots/app-login.png) |
| Workloads, PVCs, Services, HPA | ![resources](screenshots/kubectl-resources.png) |
| HPA scaling 2 → 5 | ![hpa](screenshots/hpa-scaling.png) |
| Grafana under load | ![grafana](screenshots/grafana-load.png) |
| Prometheus custom alerts | ![alerts](screenshots/prometheus-alerts.png) |

---

## Cost (approximate, us-east-1)

| Item | Per day |
|---|---|
| EKS control plane | ~$2.40 |
| 3 × t3.medium | ~$3.00 |
| NAT Gateway | ~$1.10 + data |
| NLB + EBS volumes | ~$0.80 |
| **Total** | **~$7–8 / day** |

---

## Teardown

Order matters: the NLB and EBS volumes are created by Kubernetes, not Terraform, and would block VPC deletion.

```bash
helm uninstall kps -n monitoring
kubectl delete ns vprofile monitoring      # removes NLB + EBS volumes
terraform destroy
```

Afterwards, verify that **EC2 → Load Balancers** and **EC2 → Volumes** are empty.

---

## Tech stack

AWS (EKS, VPC, EC2, EBS, NLB, IAM, S3) · Terraform · Kubernetes · Helm · Prometheus · Grafana · Alertmanager · Docker · Tomcat · MariaDB · Memcached · RabbitMQ

## Author

**Amr Sherif** — [GitHub @amrsherifahmed](https://github.com/amrsherifahmed)
