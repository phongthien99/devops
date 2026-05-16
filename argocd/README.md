# Hướng Dẫn Triển Khai ArgoCD

Hướng dẫn này triển khai ArgoCD trên k3d cluster và bootstrap GitOps bằng `root-app.yaml`. Ở giai đoạn đầu chỉ dùng `port-forward` để truy cập — **chưa cần cấu hình ingress**.

---

## Kiến trúc tổng quan

```
┌─────────────────────────────────────────────────────┐
│                  k3d cluster                        │
│                                                     │
│  ┌──────────────┐    sync     ┌──────────────────┐  │
│  │   ArgoCD     │ ──────────► │  Traefik         │  │
│  │  :8080       │    sync     │  (Ingress class) │  │
│  │              │ ──────────► │  ArgoCD Ingress  │  │
│  └──────────────┘    sync     │  Apps...         │  │
│         ▲            ──────►  └──────────────────┘  │
│         │ pull                                       │
└─────────┼───────────────────────────────────────────┘
          │
┌─────────▼───────────┐
│  Gitea (Docker)     │
│  gitops repo        │
│  http://gitea:3000  │
└─────────────────────┘
```

**Luồng bootstrap:**
1. Cài ArgoCD bằng `kubectl apply`
2. Apply `root-app.yaml` — ArgoCD bắt đầu tự sync mọi thứ từ Gitea
3. ArgoCD tự deploy: Traefik → ArgoCD Ingress → các app khác

---

## Yêu cầu

- k3d cluster đã chạy (xem [k3d/README.md](../k3d/README.md))
- Gitea đang chạy với repo `gitops` đã có code (xem [../README.md](../README.md))
- `kubectl` đã trỏ đúng context về cluster k3d
- `argocd` CLI đã cài

```bash
# Cài argocd CLI nếu chưa có
curl -sSL -o argocd https://github.com/argoproj/argo-cd/releases/latest/download/argocd-linux-amd64
chmod +x argocd && sudo mv argocd /usr/local/bin/

# Kiểm tra cluster đang chạy
kubectl get nodes

# Kiểm tra context
kubectl config current-context
# Kết quả mong đợi: k3d-simple
```

---

## Bootstrap bằng install.sh

Toàn bộ quá trình cài đặt được tự động hoá trong một script:

```bash
cd argocd/bootstrap

# Chạy với biến môi trường (khuyến nghị)
GITEA_USER=giangnt GITEA_PASSWORD=<mật-khẩu-gitea> bash install.sh

# Hoặc chạy không có biến — script sẽ hỏi mật khẩu
bash install.sh
```

Script thực hiện lần lượt:

| Bước | Hành động |
|------|-----------|
| 1 | Cài ArgoCD vào namespace `argocd` |
| 2 | Chờ tất cả deployment sẵn sàng (tối đa 5 phút) |
| 3 | Lấy mật khẩu `admin` từ secret |
| 4 | Mở `port-forward` nền lên `localhost:8080` |
| 5 | Đăng nhập ArgoCD CLI |
| 6 | Kết nối Gitea repo |
| 7 | Apply `root-app.yaml` — bắt đầu sync toàn bộ |

Sau khi chạy xong, script in ra mật khẩu admin và truy cập vào **https://localhost:8080**.

> Browser sẽ cảnh báo certificate tự ký — bấm **Advanced → Accept** để tiếp tục.

---

## Các bước thủ công (nếu không dùng script)

<details>
<summary>Mở rộng để xem từng bước</summary>

### Bước 1 — Cài đặt ArgoCD

```bash
kubectl create namespace argocd
kubectl apply -n argocd -f argocd/bootstrap/install.yaml
kubectl wait --for=condition=available deployment --all -n argocd --timeout=300s
```

### Bước 2 — Port-forward và đăng nhập

```bash
# Terminal 1: giữ mở
kubectl port-forward svc/argocd-server -n argocd 8080:443

# Terminal 2
PASS=$(kubectl get secret argocd-initial-admin-secret -n argocd \
  -o jsonpath="{.data.password}" | base64 -d)
argocd login localhost:8080 --username admin --password "$PASS" --insecure
```

### Bước 3 — Thêm Gitea repo

```bash
argocd repo add http://gitea:3000/giangnt/gitops.git \
  --username giangnt \
  --password <mật-khẩu-gitea> \
  --insecure-skip-server-verification
```

### Bước 4 — Bootstrap root-app

```bash
kubectl apply -f argocd/bootstrap/root-app.yaml
```

</details>

---

## Kết quả sau bootstrap

`root-app.yaml` là App of Apps — nó quản lý toàn bộ các Application còn lại thông qua GitOps.

ArgoCD sẽ tự động sync và tạo ra:

| Application | Namespace | Mô tả |
|-------------|-----------|-------|
| `traefik` | `traefik` | Ingress controller |
| `argocd-ingress` | `argocd` | Ingress cho ArgoCD UI |
| `ecommerce-backend` | `ecommerce-backend` | Backend service |
| `ecommerce-frontend` | `ecommerce-frontend` | Frontend service |

Theo dõi quá trình sync:

```bash
# Xem tất cả Application
kubectl get applications -n argocd

# Hoặc dùng CLI
argocd app list
```

Kết quả mong đợi sau vài phút:

```
NAME              CLUSTER                         NAMESPACE   STATUS  HEALTH
root-app          https://kubernetes.default.svc  argocd      Synced  Healthy
traefik           https://kubernetes.default.svc  traefik     Synced  Healthy
argocd-ingress    https://kubernetes.default.svc  argocd      Synced  Healthy
```

---

## Bước 6 — Kiểm tra

```bash
# Kiểm tra Traefik đã chạy
kubectl get pods -n traefik

# Kiểm tra ingress của ArgoCD
kubectl get ingress -n argocd

# Xem tất cả application trong ArgoCD
argocd app list
```

### Sync thủ công nếu cần

```bash
# Sync root-app
argocd app sync root-app

# Sync một app cụ thể
argocd app sync traefik
```

---

## Sau khi có ingress

Khi `argocd-ingress` application đã sync thành công, Traefik sẽ route traffic đến ArgoCD. Thêm vào `/etc/hosts`:

```bash
sudo sh -c 'echo "127.0.0.1 argocd.local" >> /etc/hosts'
```

Truy cập ArgoCD qua: **http://argocd.local:7080** (port k3d đã map `7080 → 80`)

Lúc này không cần `port-forward` nữa.

---

## Xử lý lỗi thường gặp

### ArgoCD không pull được repo từ Gitea

```
rpc error: dial tcp: lookup gitea: no such host
```

**Nguyên nhân:** ArgoCD pod trong cluster không resolve được hostname `gitea`.

**Fix:** Thêm entry DNS vào CoreDNS:

```bash
kubectl edit configmap coredns -n kube-system
```

Thêm vào block `data.Corefile`:

```
hosts {
    <IP-của-gitea-container>  gitea
    fallthrough
}
```

Lấy IP của Gitea container:

```bash
docker inspect gitea | grep -i ipaddress
```

Restart CoreDNS:

```bash
kubectl rollout restart deployment coredns -n kube-system
```

---

### root-app sync lỗi "project not found"

```
application references project platform which does not exist
```

**Nguyên nhân:** `root-app.yaml` sync cả Projects và Applications cùng lúc, nhưng Application sync trước khi Project được tạo.

**Fix:** Sync lại root-app sau 30 giây:

```bash
argocd app sync root-app
```

---

### ArgoCD server CrashLoopBackOff sau khi apply patch

File [argocd-server-patch.yaml](applications/platform/argocd/manifests/argocd-server-patch.yaml) thêm flag `--insecure` để ArgoCD server chạy HTTP thay vì HTTPS (cần thiết khi Traefik xử lý TLS bên ngoài).

Nếu patch chưa được apply, ArgoCD ingress sẽ bị redirect loop. Kiểm tra:

```bash
kubectl get deployment argocd-server -n argocd -o jsonpath='{.spec.template.spec.containers[0].args}'
# Kết quả phải có: --insecure
```

---

## Cấu trúc thư mục

```
argocd/
├── bootstrap/
│   └── root-app.yaml          # App of Apps — apply 1 lần duy nhất
├── projects/
│   ├── platform-project.yaml  # Project cho Traefik, ArgoCD ingress
│   └── ecommerce-project.yaml # Project cho các app ecommerce
└── applications/
    ├── platform/
    │   ├── argocd/
    │   │   ├── application.yaml          # Quản lý ArgoCD ingress
    │   │   └── manifests/
    │   │       ├── ingress.yaml          # Ingress HTTP + HTTPS cho ArgoCD
    │   │       └── argocd-server-patch.yaml  # Patch --insecure flag
    │   └── traefik/
    │       ├── application.yaml          # Quản lý Traefik
    │       ├── values.yaml               # Helm values cho Traefik
    │       └── chart/                    # Traefik Helm chart
    └── ecommerce/
        ├── backend/application.yaml
        └── frontend/application.yaml
```
