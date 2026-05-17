# Hướng Dẫn Triển Khai ArgoCD

Hướng dẫn này triển khai ArgoCD trên k3d cluster và bootstrap GitOps bằng `root-app.yaml`. Giai đoạn đầu dùng `port-forward` để truy cập, sau khi Traefik sync xong thì truy cập qua domain.

---

## Kiến trúc tổng quan

```
Browser
  │
  │ HTTPS (port 7443)
  ▼
k3d loadbalancer (7443 → 443)
  │
  │ raw TCP (TLS passthrough)
  ▼
Traefik websecure — đọc SNI, không terminate TLS
  │
  │ TCP passthrough (HostSNI: argocd.local)
  ▼
argocd-server:443 → container:8080 (HTTPS native)
  │
  │ pull manifest
  ▼
Gitea (Docker) — http://gitea:3000/giangnt/gitops.git
```

**Tại sao dùng IngressRouteTCP passthrough:**
- Traefik chuyển thẳng TCP, không terminate TLS
- argocd-server tự xử lý TLS bằng cert của nó
- gRPC (argocd CLI) hoạt động tự nhiên không cần route riêng
- Không cần patch `--insecure` vào argocd-server

**Luồng bootstrap:**
1. Cài ArgoCD từ `install.yaml` local
2. Apply `root-app.yaml` — ArgoCD tự sync mọi thứ từ Gitea
3. ArgoCD deploy: Traefik → `IngressRouteTCP` argocd.local → các app khác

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
| 1 | Tạo namespace `argocd` |
| 2 | Cài ArgoCD từ `install.yaml` local |
| 3 | Chờ tất cả deployment sẵn sàng (tối đa 5 phút) |
| 4 | Lấy mật khẩu `admin` từ secret |
| 5 | Mở `port-forward` nền lên `localhost:8080` |
| 6 | Đăng nhập ArgoCD CLI |
| 7 | Kết nối Gitea repo |
| 8 | Apply `root-app.yaml` — bắt đầu sync toàn bộ |

Sau khi chạy xong, script in ra mật khẩu admin. Truy cập tạm thời tại **https://localhost:8080**.

> Browser cảnh báo certificate tự ký — bấm **Advanced → Accept** để tiếp tục.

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
| `argocd-ingress` | `argocd` | IngressRouteTCP cho argocd.local |
| `ecommerce-backend` | `ecommerce-backend` | Backend service |
| `ecommerce-frontend` | `ecommerce-frontend` | Frontend service |

Theo dõi quá trình sync:

```bash
kubectl get applications -n argocd
argocd app list
```

Kết quả mong đợi sau vài phút:

```
NAME              STATUS  HEALTH
root-app          Synced  Healthy
traefik           Synced  Healthy
argocd-ingress    Synced  Healthy
```

---

## Truy cập ArgoCD sau khi ingress sync xong

Thêm vào `/etc/hosts`:

```bash
sudo sh -c 'echo "127.0.0.1 argocd.local" >> /etc/hosts'
```

Truy cập: **https://argocd.local:7443**

> k3d map `7443 → 443`, Traefik passthrough TLS thẳng đến argocd-server.  
> Browser cảnh báo self-signed cert của argocd-server — bấm Accept để vào.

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
# Lấy IP của Gitea container
docker inspect gitea --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}'

# Sửa CoreDNS configmap
kubectl edit configmap coredns -n kube-system
```

Thêm vào block `data.Corefile` (trước dòng `forward`):

```
hosts {
    <IP-của-gitea-container>  gitea
    fallthrough
}
```

```bash
kubectl rollout restart deployment coredns -n kube-system
```

---

### root-app sync lỗi "project not found"

```
application references project platform which does not exist
```

**Nguyên nhân:** Application sync trước khi AppProject được tạo xong.

**Fix:** Đợi 30 giây rồi sync lại:

```bash
argocd app sync root-app
```

---

### SharedResourceWarning — resource bị quản lý bởi 2 app

```
IngressRouteTCP/argocd-server is part of applications argocd/root-app and argocd-ingress
```

**Nguyên nhân:** `root-app` recurse vào thư mục `manifests/` và đọc luôn `IngressRouteTCP`.

**Fix:** Đảm bảo `root-app.yaml` exclude đúng:

```yaml
directory:
  recurse: true
  exclude: '{bootstrap/**,**/chart/**,**/manifests/**}'
```

Apply lại:

```bash
kubectl apply -f argocd/bootstrap/root-app.yaml
```

---

### Browser không vào được https://argocd.local:7443

**Kiểm tra argocd-server không chạy `--insecure`:**

```bash
kubectl get deployment argocd-server -n argocd \
  -o jsonpath='{.spec.template.spec.containers[0].args}'
# Kết quả đúng: ["/usr/local/bin/argocd-server"]
# Nếu có --insecure → fix bên dưới
```

**Fix — xoá flag `--insecure`:**

```bash
kubectl patch deployment argocd-server -n argocd --type=json \
  -p='[{"op":"replace","path":"/spec/template/spec/containers/0/args","value":["/usr/local/bin/argocd-server"]}]'

kubectl rollout status deployment/argocd-server -n argocd
```

> Với `IngressRouteTCP passthrough`, argocd-server phải serve HTTPS native.  
> Flag `--insecure` khiến server serve plain HTTP → Traefik forward TLS bytes vào HTTP server → connection reset.

---

## Cấu trúc thư mục

```
argocd/
├── bootstrap/                        # Cài đặt thủ công 1 lần duy nhất
│   ├── install.sh                    # Script tự động hoá toàn bộ bootstrap
│   ├── install.yaml                  # ArgoCD stable manifest (local, không cần internet)
│   └── root-app.yaml                 # App of Apps — kubectl apply 1 lần rồi GitOps tự lo
│
├── projects/                         # Phân vùng quyền hạn trong ArgoCD
│   ├── platform-project.yaml         # Project "platform": chứa Traefik, ArgoCD ingress
│   └── demo-project.yaml             # Project "demo": chứa các app thử nghiệm
│
└── applications/                     # Mỗi thư mục con = 1 ArgoCD Application
    ├── platform/                     # Nhóm: hạ tầng nền tảng
    │   ├── argocd/
    │   │   ├── application.yaml      # App "argocd-ingress" — quản lý ingress cho ArgoCD UI
    │   │   └── manifests/
    │   │       └── ingress.yaml      # IngressRouteTCP passthrough → argocd.local:7443
    │   └── traefik/
    │       ├── application.yaml      # App "traefik" — deploy Traefik bằng Helm chart
    │       ├── values.yaml           # Helm values: entrypoints, nodePort, LoadBalancer
    │       └── chart/                # Traefik Helm chart (local, version cố định)
    └── demo/                         # Nhóm: ứng dụng thử nghiệm
        └── whoami/
            ├── application.yaml      # App "whoami" — deploy vào namespace "demo"
            └── manifests/            # Raw manifest: Deployment + Service + Ingress
```

---

## Vai trò từng thành phần

### `bootstrap/` — Khởi động một lần

| File | Nhiệm vụ |
|------|----------|
| `install.sh` | Tự động cài ArgoCD, kết nối Gitea repo, apply root-app |
| `install.yaml` | ArgoCD manifest bản stable, lưu local để cài offline |
| `root-app.yaml` | App of Apps — điểm khởi đầu của toàn bộ GitOps, apply thủ công 1 lần |

> Sau khi `root-app` chạy, mọi thay đổi trong `projects/` và `applications/` chỉ cần **git push** — ArgoCD tự sync.

---

### `projects/` — Phân vùng quyền hạn

AppProject trong ArgoCD giống như "namespace" cho các Application — kiểm soát repo nào được dùng, namespace nào được deploy vào.

| File | Project | Cho phép deploy vào namespace |
|------|---------|-------------------------------|
| `platform-project.yaml` | `platform` | `traefik`, `argocd` |
| `demo-project.yaml` | `demo` | `demo` |

---

### `applications/platform/` — Hạ tầng nền tảng

Các app trong nhóm này phải chạy trước để các app khác có thể truy cập được.

**`traefik/`**
- Deploy Traefik Ingress Controller bằng Helm chart local
- `values.yaml` cấu hình: entrypoint `web(:80)` và `websecure(:443)`, NodePort cố định
- Là **tiền đề** để ArgoCD ingress và các app khác có thể truy cập qua domain

**`argocd/`**
- Quản lý `IngressRouteTCP` cho ArgoCD UI
- `ingress.yaml`: TLS passthrough trên `argocd.local:7443` → argocd-server tự xử lý HTTPS
- Tách riêng khỏi `root-app` để tránh SharedResourceWarning

---

### `applications/demo/` — Ứng dụng thử nghiệm

App mẫu để test Ingress, deploy flow, GitOps hoạt động đúng chưa.

**`whoami/`**
- Deploy container `traefik/whoami` — trả về thông tin request (IP, header, hostname)
- Dùng để verify Traefik routing hoạt động đúng
- ApplicationSet với 3 env: `whoami-dev`, `whoami-staging`, `whoami-prod`

---

## Quy trình GitOps CD

### Cấu trúc file (whoami làm ví dụ)

```
whoami/
  application.yaml      ← ApplicationSet quản lý 3 env
  values.yaml           ← base config dùng chung
  values-dev.yaml       ← delta: dev (image latest, host dev)
  values-staging.yaml   ← delta: staging (image tag cụ thể)
  values-prod.yaml      ← delta: prod (replicas 2, image tag cụ thể)
  chart/
    values.yaml         ← stub rỗng (Helm yêu cầu)
    templates/
```

### Nguyên tắc

| Branch | Env | Sync |
|--------|-----|------|
| `develop` | `whoami-dev` | Tự động — merge là deploy ngay |
| tag `vX.Y.Z` | `whoami-staging` | Thủ công — cập nhật `revision` trong ApplicationSet |
| tag `vX.Y.Z` | `whoami-prod` | Thủ công — cập nhật `revision` trong ApplicationSet |

---

### 1. Phát triển tính năng mới

```bash
# Tạo feature branch từ develop
git checkout develop
git checkout -b feature/ten-tinh-nang

# Làm việc, commit...
git push origin feature/ten-tinh-nang

# Tạo PR: feature → develop
# Sau khi merge, ArgoCD tự sync whoami-dev
```

---

### 2. Promote lên staging/prod

```bash
# Bước 1 — Merge develop → master (tạo PR, chờ approve)
git checkout master
git pull origin master

# Bước 2 — Cập nhật values phù hợp với prod/staging
# Sửa image tag trong values-staging.yaml và values-prod.yaml
# Ví dụ: tag: latest → tag: v1.2.0
git add argocd/applications/demo/whoami/values-staging.yaml
git add argocd/applications/demo/whoami/values-prod.yaml
git commit -m "chore: bump image tag to v1.2.0 for staging and prod"

# Bước 3 — Đánh tag release trên master
git tag v1.2.0
git push origin master --tags

# Bước 4 — Cập nhật revision trong application.yaml
# Sửa revision: v1.1.0 → v1.2.0 cho env muốn promote
git add argocd/applications/demo/whoami/application.yaml
git commit -m "chore: promote staging and prod to v1.2.0"
git push origin master

# staging tự sync (autoSync: true)
# prod cần sync thủ công: vào ArgoCD UI → whoami-prod → Sync
# hoặc dùng CLI:
argocd app sync whoami-prod
```

---

### 3. Rollback

```bash
# Chỉ cần đổi revision về tag cũ trong application.yaml
# staging: v1.2.0 → v1.1.0
git add argocd/applications/demo/whoami/application.yaml
git commit -m "revert: rollback prod to v1.1.0"
git push origin master
```

---

### 4. Thêm app mới

**Bước 1** — Tạo thư mục tương tự `whoami/`:

```
applications/demo/myapp/
  application.yaml
  values.yaml
  values-dev.yaml
  values-staging.yaml
  values-prod.yaml
  chart/
    Chart.yaml
    templates/
    values.yaml
```

**Bước 2** — `application.yaml` dùng template ApplicationSet:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: myapp
  namespace: argocd
spec:
  generators:
    - list:
        elements:
          - env: dev
            revision: develop
            valuesFile: values-dev.yaml
            namespace: myapp-dev
          - env: staging
            revision: v1.0.0
            valuesFile: values-staging.yaml
            namespace: myapp-staging
          - env: prod
            revision: v1.0.0
            valuesFile: values-prod.yaml
            namespace: myapp-prod
  template:
    metadata:
      name: "myapp-{{env}}"
    spec:
      project: demo
      source:
        repoURL: http://gitea:3000/giangnt/gitops.git
        targetRevision: "{{revision}}"
        path: argocd/applications/demo/myapp/chart
        helm:
          valueFiles:
            - ../values.yaml
            - "../{{valuesFile}}"
      destination:
        server: https://kubernetes.default.svc
        namespace: "{{namespace}}"
      syncPolicy:
        automated:
          prune: true
          selfHeal: true
        syncOptions:
          - CreateNamespace=true
```

**Bước 3** — Push lên master, ArgoCD tự tạo app.

---

### Lưu ý quan trọng

**Khi tạo branch mới** phải merge master vào trước, nếu không branch thiếu file values mới nhất:

```bash
git checkout develop
git merge master
git push origin develop
```

**Thứ tự valueFiles quan trọng** — file sau ghi đè file trước:
1. `chart/values.yaml` — Helm default (stub)
2. `../values.yaml` — base config chung
3. `../values-<env>.yaml` — delta của từng env
