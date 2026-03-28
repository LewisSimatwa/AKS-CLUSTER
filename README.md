# Secure AKS Cluster — Terraform + Longhorn + Key Vault

I built this project to get hands-on with AKS security. The goal wasn't just to spin up a Kubernetes cluster — it was to set one up the way you'd actually do it at a company that cares about security. That means no hardcoded secrets, no pods running as root, network traffic locked down by default, persistent storage with real backups, and everything provisioned through code.

---

## What I Built

A Kubernetes cluster on Azure (AKS) provisioned entirely with Terraform, with the following stack on top of it:

**Infrastructure**

- AKS cluster running Kubernetes 1.32 with a SystemAssigned managed identity
- Azure Container Registry so the cluster can pull images without using admin credentials
- Azure Key Vault to store application secrets — pods read from it at runtime, nothing is hardcoded in any YAML file
- Azure Blob Storage as an offsite backup target for Longhorn volumes
- A dedicated VNet and subnet for the cluster

**Storage**

- Longhorn installed via Helm — this gives the cluster its own distributed block storage layer
- The sample app uses a 1Gi Longhorn PersistentVolumeClaim so there's real stateful data to work with
- Longhorn is configured to back up to the Azure Blob Storage container Terraform provisioned

**Security — this was the main focus**

_Secrets:_ The Key Vault Secrets Store CSI driver is installed on the cluster. Instead of putting secrets in environment variables or Kubernetes Secrets objects, the pod mounts the secret as a file directly from Key Vault. You can see it working by running `kubectl exec` into the pod and reading `/mnt/secrets/app-secret` — it prints the value straight from the vault.

_Pod security:_ The deployment runs as a non-root user (UID 101), drops all Linux capabilities, blocks privilege escalation, and applies the default seccomp profile. I also set CPU and memory limits on the container — something that's easy to skip but causes real problems in production when a noisy pod starves other workloads.

_Network Policy:_ There's a default-deny NetworkPolicy on the default namespace — all pod-to-pod traffic is blocked unless explicitly allowed. A second policy then opens up exactly what the app needs: inbound HTTP and outbound HTTPS/DNS. Azure's network policy engine (azure-npm) enforces this at the node level.

_RBAC:_ Two ClusterRoles — one read-only (for monitoring/auditing) and one deploy role (for CI/CD pipelines). Neither uses wildcard permissions.

---

## What It Looks Like Running

```
Internet
    │
    ▼
LoadBalancer (port 80)
    │
    ▼
sample-app pod (nginx-unprivileged, non-root)
    ├── /mnt/secrets/app-secret  ◄── read live from Azure Key Vault
    └── /usr/share/nginx/html/data  ◄── Longhorn PVC (1Gi)
                                              │
                                              ▼
                                    Azure Blob Storage
                                    (longhorn-backups container)
```

---

## Tools

| Tool             | Version |
| ---------------- | ------- |
| Terraform        | 1.14.8  |
| Azure CLI        | 2.84.0  |
| kubectl          | 1.34.1  |
| Helm             | 4.1.3   |
| Kubernetes (AKS) | 1.32    |
| Longhorn         | 1.7.2   |

---

## How to Run This Yourself

### 1. Log in to Azure

```bash
az login
```

### 2. Provision the infrastructure

```bash
cd terraform/
cp terraform.tfvars.example terraform.tfvars
terraform init
terraform plan -out=plan.tfplan
terraform apply "plan.tfplan"
```

This creates the AKS cluster, ACR, Key Vault, storage account, and VNet. The AKS cluster takes about 4-5 minutes.

### 3. Connect kubectl to the cluster

```bash
az aks get-credentials --resource-group aks-secure-rg --name secure-aks
kubectl get nodes
```

Both nodes should show `Ready`.

### 4. Install Longhorn

```bash
helm repo add longhorn https://charts.longhorn.io
helm repo update
kubectl create namespace longhorn-system
helm install longhorn longhorn/longhorn --namespace longhorn-system --version 1.7.2
```

Wait for all pods in `longhorn-system` to reach `Running` status:

```bash
kubectl get pods -n longhorn-system --watch
```

### 5. Connect Longhorn to Azure Blob Storage

Get the storage account key Terraform created:

```bash
cd terraform/
terraform output -raw storage_account_key
```

Fill that into `kubernetes/longhorn/backup-secret.yaml`, then:

```bash
kubectl apply -f kubernetes/longhorn/backup-secret.yaml

kubectl patch setting backup-target -n longhorn-system \
  --type=merge -p '{"value":"azblob://longhorn-backups@core.windows.net/"}'

kubectl patch setting backup-target-credential-secret -n longhorn-system \
  --type=merge -p '{"value":"longhorn-backup-secret"}'
```

### 6. Deploy everything

```bash
kubectl apply -f kubernetes/rbac/readonly-role.yaml
kubectl apply -f kubernetes/rbac/deploy-role.yaml
kubectl apply -f kubernetes/network-policy/default-deny.yaml
kubectl apply -f kubernetes/network-policy/allow-app.yaml
kubectl apply -f kubernetes/app/secret-provider.yaml
kubectl apply -f kubernetes/app/pvc.yaml
kubectl apply -f kubernetes/app/deployment.yaml
```

### 7. Verify it all works

```bash
kubectl get pods -A
kubectl get pvc
kubectl get service sample-app-service
kubectl exec -it deployment/sample-app -- cat /mnt/secrets/app-secret
```

That last command should print `my-super-secret-value` — the secret is being read live from Key Vault, not from any file in this repo.

Open `http://EXTERNAL_IP` in a browser and you should see the nginx welcome page.

### 8. Tear it down

```bash
cd terraform/
terraform destroy
```

---

## Things I Had to Figure Out Along the Way

**VM SKU availability** — `Standard_B2s` was sold out in East US on my free-tier subscription. I queried available SKUs with `az vm list-skus` and switched to `Standard_DC2s_v3` in West US. Same fix I used in a previous project — it's a common free-tier constraint worth knowing about.

**Kubernetes version** — version `1.31` is LTS-only and requires the Premium cluster tier. Checked supported versions with `az aks get-versions --location westus` and switched to `1.32`.

**Key Vault CSI authentication** — the CSI driver was failing with a federated identity error because Workload Identity wasn't configured on the cluster. The fix was switching the `SecretProviderClass` to use `useVMManagedIdentity: "true"` with the explicit client ID of the secrets provider managed identity. You get that ID with:

```bash
az aks show --resource-group aks-secure-rg --name secure-aks \
  --query "addonProfiles.azureKeyvaultSecretsProvider.identity.clientId" -o tsv
```

**nginx + non-root** — the standard `nginx:alpine` image crashes when you set `runAsNonRoot: true` because it tries to create temp directories as root. Switched to `nginxinc/nginx-unprivileged:alpine` which is specifically built for non-root environments and listens on port 8080 instead of 80.

---

## What I'd Do Differently in Production

A few things I'd add if this were a real workload:

- **Workload Identity instead of VM managed identity** — gives each pod its own identity with least-privilege access to Key Vault rather than sharing the node's identity
- **Private cluster** — disable the public API server endpoint so kubectl can only connect via VPN or a jump host
- **Scheduled Longhorn snapshots** — set up recurring snapshot policies on PVCs for point-in-time recovery
- **Azure Policy add-on** — enforce pod security standards across the whole cluster via policy rather than relying on individual deployment configs
- **Defender for Containers** — runtime threat detection on the cluster
- **Ingress controller + TLS** — replace the raw LoadBalancer with an nginx ingress and cert-manager for proper HTTPS
- **Remote Terraform state** — state in Azure Blob Storage with locking so it's safe to collaborate on
