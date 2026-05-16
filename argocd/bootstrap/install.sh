#!/usr/bin/env bash
set -euo pipefail

# ── Config ──────────────────────────────────────────────────────────────────
ARGOCD_NS="argocd"
ARGOCD_PORT=8080
GITEA_REPO="${GITEA_REPO:-http://gitea:3000/giangnt/gitops.git}"
GITEA_USER="${GITEA_USER:-giangnt}"
GITEA_PASSWORD="${GITEA_PASSWORD:-}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── Colors ───────────────────────────────────────────────────────────────────
GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
log()  { echo -e "${GREEN}[+]${NC} $1"; }
warn() { echo -e "${YELLOW}[!]${NC} $1"; }
die()  { echo -e "${RED}[✗]${NC} $1" >&2; exit 1; }

# ── Helpers ──────────────────────────────────────────────────────────────────
require() { command -v "$1" &>/dev/null || die "Cần cài '$1' trước khi chạy script này"; }

stop_portforward() {
  [[ -n "${PF_PID:-}" ]] && kill "$PF_PID" 2>/dev/null && wait "$PF_PID" 2>/dev/null || true
}
trap stop_portforward EXIT

# ── Preflight ────────────────────────────────────────────────────────────────
require kubectl
require argocd

log "Kiểm tra kết nối cluster..."
kubectl cluster-info --request-timeout=5s > /dev/null || die "kubectl không kết nối được cluster"

if [[ -z "$GITEA_PASSWORD" ]]; then
  read -rsp "Nhập mật khẩu Gitea cho user '$GITEA_USER': " GITEA_PASSWORD
  echo
fi

# ── Bước 1: Cài ArgoCD ───────────────────────────────────────────────────────
log "Tạo namespace '$ARGOCD_NS'..."
kubectl create namespace "$ARGOCD_NS" --dry-run=client -o yaml | kubectl apply -f -

log "Cài đặt ArgoCD (stable)..."
kubectl apply -n "$ARGOCD_NS" -f "${SCRIPT_DIR}/install.yaml"

# ── Bước 2: Chờ sẵn sàng ────────────────────────────────────────────────────
log "Chờ ArgoCD pods sẵn sàng (tối đa 5 phút)..."
kubectl wait --for=condition=available deployment \
  argocd-server argocd-repo-server argocd-applicationset-controller \
  -n "$ARGOCD_NS" --timeout=300s

# ── Bước 3: Lấy mật khẩu admin ──────────────────────────────────────────────
log "Lấy mật khẩu admin..."
ADMIN_PASSWORD=$(kubectl get secret argocd-initial-admin-secret \
  -n "$ARGOCD_NS" -o jsonpath="{.data.password}" | base64 -d)

# ── Bước 4: Port-forward nền ─────────────────────────────────────────────────
log "Mở port-forward localhost:${ARGOCD_PORT} → argocd-server:443..."
kubectl port-forward svc/argocd-server -n "$ARGOCD_NS" "${ARGOCD_PORT}:443" &>/dev/null &
PF_PID=$!

# Chờ port mở
for i in $(seq 1 15); do
  nc -z localhost "$ARGOCD_PORT" 2>/dev/null && break
  [[ $i -eq 15 ]] && die "Port-forward không mở được sau 15 giây"
  sleep 1
done

# ── Bước 5: Đăng nhập ArgoCD CLI ─────────────────────────────────────────────
log "Đăng nhập ArgoCD..."
argocd login "localhost:${ARGOCD_PORT}" \
  --username admin \
  --password "$ADMIN_PASSWORD" \
  --insecure

# ── Bước 6: Thêm Gitea repo ──────────────────────────────────────────────────
log "Kết nối Gitea repo: ${GITEA_REPO}..."
argocd repo add "$GITEA_REPO" \
  --username "$GITEA_USER" \
  --password "$GITEA_PASSWORD" \
  --insecure-skip-server-verification

# ── Bước 7: Bootstrap root-app ───────────────────────────────────────────────
log "Apply root-app.yaml..."
kubectl apply -f "${SCRIPT_DIR}/root-app.yaml"

# ── Kết quả ──────────────────────────────────────────────────────────────────
echo
echo -e "${GREEN}════════════════════════════════════════${NC}"
echo -e "${GREEN}  ArgoCD đã bootstrap thành công!       ${NC}"
echo -e "${GREEN}════════════════════════════════════════${NC}"
echo
echo "  UI (port-forward): https://localhost:${ARGOCD_PORT}"
echo "  Username          : admin"
echo "  Password          : ${ADMIN_PASSWORD}"
echo
warn "Đổi mật khẩu ngay sau khi đăng nhập: User Info → Update Password"
echo
log "Theo dõi sync:"
echo "  kubectl get applications -n argocd -w"
echo "  argocd app list"
echo
log "Sau khi Traefik + ingress sync xong, thêm vào /etc/hosts:"
echo "  127.0.0.1  argocd.local"
echo "  Rồi truy cập: http://argocd.local:7080"
