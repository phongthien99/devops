# Hướng Dẫn Triển Khai K3d

K3d là công cụ tạo cluster Kubernetes (k3s) chạy trong Docker container, phù hợp cho môi trường phát triển và test.

## Yêu Cầu

- Docker >= 20.10
- kubectl >= 1.21
- k3d >= 5.0

```bash
# Cài đặt k3d
curl -s https://raw.githubusercontent.com/k3d-io/k3d/main/install.sh | bash

# Kiểm tra phiên bản
k3d version
kubectl version --client
```

---

## Cấu Hình Cluster (`k3d.yaml`)

```yaml
apiVersion: k3d.io/v1alpha5
kind: Simple
metadata:
  name: mycluster
servers: 1       # Số lượng control-plane node
agents: 2        # Số lượng worker node
ports:
  - port: 8080:80      # HTTP: host:container
    nodeFilters:
      - loadbalancer
  - port: 8443:443     # HTTPS: host:container
    nodeFilters:
      - loadbalancer
options:
  k3d:
    wait: true
    timeout: "60s"
  k3s:
    extraArgs:
      - arg: --disable=traefik   # Tắt Traefik ingress mặc định
        nodeFilters:
          - server:*
  kubeconfig:
    updateDefaultKubeconfig: true   # Tự động cập nhật kubeconfig
    switchCurrentContext: true       # Chuyển context sang cluster mới
```

---

## Tạo Cluster

```bash
# Tạo cluster từ file config
k3d cluster create --config k3d.yaml

# Hoặc tạo nhanh không cần file config
k3d cluster create mycluster --servers 1 --agents 2
```

---

## Kiểm Tra Cluster

```bash
# Liệt kê tất cả clusters
k3d cluster list

# Xem thông tin chi tiết một cluster
k3d cluster list mycluster

# Kiểm tra nodes
kubectl get nodes

# Kiểm tra cluster info
kubectl cluster-info

# Xem toàn bộ tài nguyên trong cluster
kubectl get all --all-namespaces
```

---

## Quản Lý Cluster

### Dừng cluster (tạm dừng, không xóa dữ liệu)

```bash
k3d cluster stop mycluster

# Kiểm tra trạng thái
k3d cluster list
```

### Khởi động lại cluster

```bash
k3d cluster start mycluster

# Kiểm tra nodes sau khi start
kubectl get nodes
```

### Xóa cluster

```bash
# Xóa một cluster cụ thể
k3d cluster delete mycluster

# Xóa tất cả clusters
k3d cluster delete --all
```

---

## Quản Lý Node

```bash
# Thêm agent node vào cluster đang chạy
k3d node create mynode --cluster mycluster --role agent

# Liệt kê nodes của cluster
k3d node list

# Xóa một node
k3d node delete k3d-mycluster-agent-0
```

---

## Quản Lý Registry (Image)

```bash
# Tạo local registry để push image không cần Docker Hub
k3d registry create myregistry --port 5001

# Liệt kê registry
k3d registry list

# Sử dụng registry trong cluster
k3d cluster create mycluster --registry-use k3d-myregistry:5001

# Import image từ host vào cluster (thay cho push lên registry)
k3d image import myimage:latest --cluster mycluster
```

---

## Quản Lý Kubeconfig

```bash
# Xem kubeconfig của cluster
k3d kubeconfig get mycluster

# Merge vào kubeconfig mặc định (~/.kube/config)
k3d kubeconfig merge mycluster --kubeconfig-merge-default

# Chuyển context sang cluster k3d
kubectl config use-context k3d-mycluster

# Kiểm tra context hiện tại
kubectl config current-context
```

---

## Triển Khai Ứng Dụng Mẫu

### Deploy Nginx

```bash
kubectl create deployment nginx --image=nginx
kubectl expose deployment nginx --port=80 --type=ClusterIP

# Kiểm tra
kubectl get pods
kubectl get svc
```

### Truy cập qua port-forward

```bash
kubectl port-forward svc/nginx 8081:80
# Truy cập: http://localhost:8081
```

### Truy cập qua LoadBalancer (port đã map trong k3d.yaml)

```bash
# Tạo service type LoadBalancer hoặc dùng Ingress
# Port 8080 (host) -> 80 (loadbalancer) -> service trong cluster
```

---

## Tích Hợp Ingress (NGINX Ingress Controller)

Vì đã tắt Traefik trong config, cần cài NGINX Ingress:

```bash
# Cài NGINX Ingress Controller
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/main/deploy/static/provider/cloud/deploy.yaml

# Kiểm tra
kubectl get pods -n ingress-nginx

# Tạo Ingress resource
cat <<EOF | kubectl apply -f -
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: nginx-ingress
  annotations:
    nginx.ingress.kubernetes.io/rewrite-target: /
spec:
  ingressClassName: nginx
  rules:
    - host: myapp.local
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: nginx
                port:
                  number: 80
EOF
```

---

## Một Số Lệnh Hữu Ích

```bash
# Xem logs của node (container Docker)
docker logs k3d-mycluster-server-0

# Vào shell bên trong node
docker exec -it k3d-mycluster-server-0 sh

# Xem tất cả containers của cluster
docker ps | grep mycluster

# Debug pod không chạy được
kubectl describe pod <pod-name>
kubectl logs <pod-name>
```

---

## Luồng Làm Việc Thông Thường

```
1. k3d cluster create --config k3d.yaml   # Tạo cluster
2. kubectl get nodes                        # Kiểm tra nodes sẵn sàng
3. k3d image import <image> --cluster mycluster  # Import image nếu cần
4. kubectl apply -f deployment.yaml        # Deploy ứng dụng
5. kubectl get pods -w                     # Theo dõi trạng thái pods
6. k3d cluster stop mycluster              # Tạm dừng khi không dùng
7. k3d cluster delete mycluster            # Dọn dẹp khi xong
```
