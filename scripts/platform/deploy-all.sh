#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GITOPS_REPO_URL="${GITOPS_REPO_URL:-https://github.com/NT548-R12-DevOps-Technology/kubernetes-hub.git}"

echo "=== [1/6] Kiểm tra kết nối cụm k0s ==="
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
    10.0.11.*) zone="ap-southeast-1a" ;;
    10.0.12.*) zone="ap-southeast-1b" ;;
    10.0.13.*) zone="ap-southeast-1c" ;;
    *) zone="" ;;
  esac

  if [ -n "$zone" ]; then
    kubectl label node "$node_name" "topology.kubernetes.io/zone=${zone}" --overwrite
  else
    echo " - [WARN] Không xác định được AZ cho $node_name ($node_ip), bỏ qua."
  fi
done < <(kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.addresses[?(@.type=="InternalIP")].address}{"\n"}{end}')

echo "=== [3/6] Cài đặt Sealed Secrets, Argo CD & Metrics Server (nếu thiếu) ==="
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

echo "=== [5/6] Đảm bảo 3 namespace dev, stag, prod và mã hóa SealedSecrets ==="
for ns in dev stag prod; do
  kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -
done

if [ "${SEAL_SECRETS:-false}" = "true" ]; then
  ENV_NAME=dev NAMESPACE=dev "$ROOT_DIR/scripts/secrets/generate-sealed-secrets.sh"
  ENV_NAME=staging NAMESPACE=stag "$ROOT_DIR/scripts/secrets/generate-sealed-secrets.sh"
  ENV_NAME=prod NAMESPACE=prod "$ROOT_DIR/scripts/secrets/generate-sealed-secrets.sh"
  echo " - Đã tạo SealedSecrets cho dev, staging, prod. Nhớ bật '- secrets' và git push nếu có thay đổi!"
fi

echo "=== [6/6] Apply Argo CD Root App (App-of-Apps) ==="
kubectl apply -f "$ROOT_DIR/argocd/root-app.yaml"

echo ""
echo "Hoàn tất! Kiểm tra trạng thái bằng:"
echo "  kubectl get applications -n argocd"
echo "  kubectl get pods -n dev"
echo "  kubectl get pods -n stag"
echo "  kubectl get pods -n prod -o wide"
echo "  kubectl get hpa -n stag"
