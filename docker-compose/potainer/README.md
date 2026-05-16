# Portainer

Giao diện web quản lý Docker container và Kubernetes cluster.

## Thông tin truy cập

| UI | URL |
|----|-----|
| HTTP | http://localhost:9900 |
| HTTPS | https://localhost:9943 |

## Khởi động

```bash
docker compose up -d
```

## Kết nối k3d cluster

### 1. Đảm bảo k3d cluster đang chạy và cùng network `devops`

```bash
k3d cluster create --config ../../k3d/k3d.yaml
```

### 2. Deploy Portainer Agent lên cluster

```bash
kubectl apply -f https://downloads.portainer.io/ce2-27/portainer-agent-k8s-lb.yaml
```

### 3. Cố định NodePort thành 32410

```bash
kubectl patch svc portainer-agent -n portainer --type='json' \
  -p='[{"op":"replace","path":"/spec/ports/0/nodePort","value":32410}]'
```

### 4. Kiểm tra pod Running

```bash
kubectl get pods -n portainer
kubectl get svc -n portainer
```

### 5. Kết nối trong Portainer UI

- Vào `https://localhost:9943`
- **Environments → Add environment → Kubernetes → Agent**
- **Environment URL**: `192.168.112.4:32410`
- Nhấn **Connect**

## Xử lý lỗi thường gặp

### Pod Pending do DiskPressure

```bash
kubectl taint node k3d-simple-agent-0 node.kubernetes.io/disk-pressure:NoSchedule-
kubectl taint node k3d-simple-agent-1 node.kubernetes.io/disk-pressure:NoSchedule-
kubectl taint node k3d-simple-server-0 node.kubernetes.io/disk-pressure:NoSchedule-
```

### Xóa evicted pods

```bash
kubectl delete pods -n portainer --field-selector=status.phase==Failed
```

### Kiểm tra node IP (nếu IP thay đổi)

```bash
docker inspect k3d-simple-server-0 --format '{{json .NetworkSettings.Networks}}' \
  | python3 -c "import sys,json; nets=json.load(sys.stdin); [print(f'{k}: {v[\"IPAddress\"]}') for k,v in nets.items()]"
```

## Sơ đồ kết nối

```
Portainer UI (localhost:9943)
    │
    │ docker-compose network: devops
    ▼
Portainer container (192.168.112.3)
    │
    │ :32410 (NodePort)
    ▼
k3d-simple-server-0 (192.168.112.4)
    │
    ▼
portainer-agent pod (namespace: portainer)
```

## Ports

| Host | Container | Mục đích |
|------|-----------|----------|
| 9900 | 9000 | HTTP UI |
| 9943 | 9443 | HTTPS UI |
| 8800 | 8000 | Agent tunnel |
