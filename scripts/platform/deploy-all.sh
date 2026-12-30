#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_NAME="${ENV_NAME:-staging}"
GITOPS_REPO_URL="${GITOPS_REPO_URL:-https://github.com/NT548-R12-DevOps-Technology/kubernetes-hub.git}"

case "$ENV_NAME" in
  dev)
    TARGET_NS="dev"
    ARGOCD_NODEPORT=30441
    APP_FILE="$ROOT_DIR/argocd/applications/mini-ecommerce-dev.yaml"
    ;;
  stag|staging)
    ENV_NAME="staging"
    TARGET_NS="stag"
    ARGOCD_NODEPORT=30442
    APP_FILE="$ROOT_DIR/argocd/applications/mini-ecommerce-staging.yaml"
    ;;
  prod|production)
    ENV_NAME="prod"
    TARGET_NS="prod"
    ARGOCD_NODEPORT=30443
    APP_FILE="$ROOT_DIR/argocd/applications/mini-ecommerce-prod.yaml"
    ;;
  *)
    echo "[ERROR] ENV_NAME không hợp lệ: $ENV_NAME (chọn: dev | staging | prod)"
    exit 1
    ;;
esac

echo "=== [1/6] Kiểm tra kết nối cụm k0s (ENV=$ENV_NAME, NS=$TARGET_NS) ==="
kubectl cluster-info >/dev/null
kubectl get nodes

echo "=== [2/6] Tự động gắn label AZ cho Worker nodes (theo subnet 10.0.11/12/13) ==="
while read -r node_name node_ip; do
  [ -z "$node_name" ] && continue
  current_zone="$(kubectl get node "$node_name" -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}' 2>/dev/null || true)"
  if [ -n "$current_zone" ]; then
    echo " - $node_name ($node_ip) đã có zone=$current_zone"
    continue
  fi

  case "$node_ip" in
    10.*.11.*|10.19.101.*|10.19.111.*|10.19.121.*) zone="ap-southeast-1a" ;;
    10.*.12.*|10.19.102.*|10.19.112.*|10.19.122.*) zone="ap-southeast-1b" ;;
    10.*.13.*|10.19.103.*|10.19.113.*|10.19.123.*) zone="ap-southeast-1c" ;;
    *) zone="" ;;
  esac

  if [ -n "$zone" ]; then
    kubectl label node "$node_name" "topology.kubernetes.io/zone=${zone}" --overwrite
  fi
done < <(kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.addresses[?(@.type=="InternalIP")].address}{"\n"}{end}')

echo "=== [3/6] Cài đặt Sealed Secrets, Argo CD & Metrics Server ==="
if ! kubectl -n kube-system get deploy sealed-secrets-controller >/dev/null 2>&1; then
  kubectl apply -f https://github.com/bitnami-labs/sealed-secrets/releases/latest/download/controller.yaml
  kubectl -n kube-system rollout status deploy/sealed-secrets-controller --timeout=180s
else
  echo " - sealed-secrets-controller đã sẵn sàng."
fi

if ! kubectl -n argocd get deploy argocd-server >/dev/null 2>&1; then
  "$ROOT_DIR/scripts/platform/install-argocd.sh"
else
  echo " - argocd đã sẵn sàng."
fi

# Mở NodePort riêng cho Argo CD theo từng cụm (dev: 30441, staging: 30442, prod: 30443)
kubectl -n argocd patch svc argocd-server -p "{\"spec\": {\"type\": \"NodePort\", \"ports\": [{\"name\": \"https\", \"port\": 443, \"protocol\": \"TCP\", \"targetPort\": 8080, \"nodePort\": ${ARGOCD_NODEPORT}}]}}" >/dev/null

# Custom health check cho Ingress trên k0s (không có EXTERNAL-IP từ CCM) để Argo CD hiện Healthy
kubectl -n argocd patch configmap argocd-cm --type merge -p '{
  "data": {
    "resource.customizations.health.networking.k8s.io_Ingress": "hs = {}\nhs.status = \"Healthy\"\nhs.message = \"Ingress is configured (external ALB)\"\nreturn hs\n"
  }
}' >/dev/null
kubectl -n argocd rollout restart statefulset/argocd-application-controller >/dev/null || true

if ! kubectl -n kube-system get deploy metrics-server >/dev/null 2>&1; then
  kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
  kubectl -n kube-system patch deploy metrics-server --type='json' \
    -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' || true
  kubectl -n kube-system rollout status deploy/metrics-server --timeout=180s || true
else
  echo " - metrics-server đã sẵn sàng."
fi

echo "=== [4/6] Cấu hình Argo CD Repository Secret (nếu có GITOPS_TOKEN) ==="
if [ -n "${GITOPS_TOKEN:-}" ]; then
  kubectl -n argocd apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: repo-kubernetes-hub
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repository
stringData:
  type: git
  url: ${GITOPS_REPO_URL}
  username: ${GITOPS_USER:-git}
  password: ${GITOPS_TOKEN}
EOF
else
  echo " - Không có biến GITOPS_TOKEN (bỏ qua nếu repo là Public hoặc đã connect trên UI)."
fi

echo "=== [5/6] Đảm bảo namespace $TARGET_NS và mã hóa SealedSecrets (nếu SEAL_SECRETS=true) ==="
kubectl create namespace "$TARGET_NS" --dry-run=client -o yaml | kubectl apply -f -

if [ "${SEAL_SECRETS:-false}" = "true" ]; then
  ENV_NAME="$ENV_NAME" NAMESPACE="$TARGET_NS" "$ROOT_DIR/scripts/secrets/generate-sealed-secrets.sh"
  echo " - Đã tạo SealedSecrets cho $ENV_NAME (namespace $TARGET_NS). Nhớ git push trước khi Argo CD sync!"
fi

echo "=== [6/6] Apply Argo CD Application cho $ENV_NAME ==="
kubectl apply -f "$APP_FILE"

NODE_IP="$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null || echo '<NODE_IP>')"
echo ""
echo "Hoàn tất cho cụm $ENV_NAME! Kiểm tra trạng thái:"
echo "  kubectl get applications -n argocd"
echo "  kubectl get pods -n $TARGET_NS -o wide"
echo "  Argo CD UI (qua VPN): https://${NODE_IP}:${ARGOCD_NODEPORT}"
