# Kubernetes Hub

This repository contains Kubernetes manifests and GitOps configuration for the [Mini E-commerce system](https://github.com/NT548-R12-DevOps-Technology/mini-ecommerce-microservices).

## Table of Contents

- [Repository Overview](#1-repository-overview)
- [Deploy Application](#2-deploy-mini-e-commerce-to-the-cluster)

## 1. Repository Overview

This section summarizes the target deployment topology and the main environments used by this repository.

### Validated Environments

All manifests in this repository are validated on local Minikube and k0s dev clusters.

### Application Overview

![Application Overview](images/application.png)

### Deployment and Namespace

![Deployment and Namespace](images/deployment.png)

### Services

![Services](images/svc.png)

### Network

![Network](images/network.png)

## 2. Deploy Mini E-commerce to the Cluster

### 2.1 Prerequisites

- A running Kubernetes cluster
- `kubectl`
- NGINX Ingress Controller installed in the cluster

### 2.2 Prepare Static Secrets

This fork deploys directly with `kubectl apply -k`, so create the plain Kubernetes Secret files locally before applying the overlay.

Copy the secret templates:

```bash
cp base/api-gateway/auth-jwt-secret.yaml.example base/api-gateway/auth-jwt-secret.yaml

for db in user-db product-db order-db inventory-db payment-db; do
  cp "base/databases/$db/secret.yaml.example" "base/databases/$db/secret.yaml"
done
```

Then edit the copied files with the values for your target cluster:

- `base/api-gateway/auth-jwt-secret.yaml`
- `base/databases/user-db/secret.yaml`
- `base/databases/product-db/secret.yaml`
- `base/databases/order-db/secret.yaml`
- `base/databases/inventory-db/secret.yaml`
- `base/databases/payment-db/secret.yaml`

For `base/api-gateway/auth-jwt-secret.yaml`, generate strong random values instead of using placeholder text:

```bash
openssl rand -base64 32
openssl rand -base64 32
```

Use the generated values for:

- `JWT_SECRET`
- `INTERNAL_SERVICE_TOKEN`

### 2.3 Deploy `dev` Cluster (Argo CD + SealedSecrets)

#### Option A: Automated bootstrap & GitOps deploy (Recommended)

Run from the repo root (installs Sealed Secrets, Argo CD, Metrics Server, seals `dev` secrets, and applies `argocd/applications/mini-ecommerce-dev.yaml`):

```bash
SEAL_SECRETS=true ./scripts/platform/deploy-dev.sh
# If the repository is private:
# GITOPS_TOKEN=<TOKEN> SEAL_SECRETS=true ./scripts/platform/deploy-dev.sh
```

Then commit and push the sealed secrets in `overlays/dev/secrets/` to `main` so Argo CD syncs automatically.

*(For `staging` and `prod` clusters, run `./scripts/platform/deploy-staging.sh` and `./scripts/platform/deploy-prod.sh` respectively.)*

#### Option B: Direct `kubectl apply -k` to `dev`

```bash
kubectl create namespace dev --dry-run=client -o yaml | kubectl apply -f -
ENV_NAME=dev NAMESPACE=dev ./scripts/secrets/generate-sealed-secrets.sh
kubectl apply -k overlays/dev
```

### 2.4 Verify Deployment

```bash
kubectl get applications -n argocd
kubectl get pods,svc,ingress -n dev
```

Get the Argo CD `admin` password and open the UI via OpenVPN + NodePort:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo
```

| Environment | Argo CD UI (over OpenVPN) | App Ingress (`ingress-nginx` NodePort `30293`) |
| :--- | :--- | :--- |
| `dev` | `https://10.19.101.11:30441` | `http://10.19.101.11:30293` |
| `staging` | `https://10.19.111.11:30442` | `http://10.19.111.11:30293` |
| `prod` | `https://10.19.121.11:30443` | `http://10.19.121.11:30293` |

Quick smoke check through `ingress-nginx` NodePort `30293` (over OpenVPN):

```bash
# dev / staging / prod
curl -I http://10.19.101.11:30293/api/users/health
curl -I http://10.19.111.11:30293/api/users/health
curl -I http://10.19.121.11:30293/api/users/health
```

### 2.5 Re-Apply After Changes

When using Argo CD, pushing changes on `main` syncs automatically. If applying manually:

```bash
kubectl apply -k overlays/dev
```

### 2.6 Backup & Restore Sealed Secrets Key (Rebuild Without Re-Sealing)

Each cluster (`dev`, `staging`, `prod`) uses its own Sealed Secrets RSA keypair in `kube-system`. Back up each cluster's key **locally** (never commit it to Git) so you can rebuild a cluster later without re-generating or re-committing `overlays/<env>/secrets/`:

**Backup key once (per cluster):**
```bash
kubectl --kubeconfig ~/.kube/config-dev     -n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml > ~/.kube/sealed-secrets-key-dev.yaml
kubectl --kubeconfig ~/.kube/config-staging -n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml > ~/.kube/sealed-secrets-key-staging.yaml
kubectl --kubeconfig ~/.kube/config-prod    -n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml > ~/.kube/sealed-secrets-key-prod.yaml
```

**Restore key on a freshly rebuilt cluster (example for `staging`):**
```bash
export KUBECONFIG=~/.kube/config-staging

# 1. Restore the original cluster key and restart sealed-secrets-controller (after installing it, or run deploy without SEAL_SECRETS=true first)
./scripts/platform/deploy-staging.sh
kubectl apply -f ~/.kube/sealed-secrets-key-staging.yaml
kubectl -n kube-system rollout restart deploy/sealed-secrets-controller
```

Once the controller restarts with the restored key, Argo CD automatically unseals all existing `SealedSecret` manifests in `overlays/staging/secrets/` with no new Git commits required.
