# DevOps Local Stack

Self-hosted CI/CD stack chạy hoàn toàn trên local với Docker. Bao gồm Git server, CI/CD pipeline và Container Registry.

## Kiến trúc

```
┌─────────────┐     OAuth2      ┌──────────────────┐
│   Gitea     │◄───────────────►│ Woodpecker Server │
│  :3000      │   webhook/push  │      :8000        │
└─────────────┘                 └────────┬─────────┘
                                         │ gRPC :9000
                                ┌────────▼─────────┐
                                │ Woodpecker Agent  │
                                │  (Docker backend) │
                                └────────┬─────────┘
                                         │ push image
                                ┌────────▼─────────┐
                                │    Zot Registry   │
                                │      :5000        │
                                └──────────────────┘
```

## Services

| Service | Image | Port | Mô tả |
|---------|-------|------|-------|
| Gitea | `gitea/gitea:latest` | `3000` (HTTP), `2222` (SSH) | Git server |
| Woodpecker Server | `woodpeckerci/woodpecker-server:v3.14.1` | `8000` | CI/CD web UI & API |
| Woodpecker Agent | `woodpeckerci/woodpecker-agent:v3.14.1` | - | Chạy pipeline jobs |
| Zot | `ghcr.io/project-zot/zot:latest` | `5000` (HTTPS) | OCI Container Registry |

Tất cả services giao tiếp qua Docker network `devops`.

## Yêu cầu

- Docker Engine
- Docker Compose v2

## Cấu hình /etc/hosts

Vì các service dùng hostname nội bộ (`gitea`, `woodpecker-server`), cần thêm vào `/etc/hosts` trên máy host để browser resolve đúng:

```bash
sudo sh -c 'echo "127.0.0.1 gitea" >> /etc/hosts'
sudo sh -c 'echo "127.0.0.1 woodpecker-server" >> /etc/hosts'
```

Hoặc chỉnh sửa thủ công file `/etc/hosts` và thêm:

```
127.0.0.1 gitea
127.0.0.1 woodpecker-server
```

Sau đó truy cập bằng:

| Service | URL |
|---------|-----|
| Gitea | http://gitea:3000 |
| Woodpecker | http://woodpecker-server:8000 |

## Khởi động

### 1. Tạo network dùng chung

```bash
docker network create devops
```

### 2. Khởi động từng service theo thứ tự

```bash
# 1. Git server
cd docker-compose/gittea
docker compose up -d

# 2. Container registry
cd ../zot
docker compose up -d

# 3. CI/CD
cd ../woodpecker
docker compose up -d
```

### 3. Truy cập

| Service | URL |
|---------|-----|
| Gitea | http://localhost:3000 |
| Woodpecker | http://localhost:8000 |
| Zot Registry | https://zot:5000 |

## Cấu hình Woodpecker Agent Token

Agent dùng `WOODPECKER_AGENT_SECRET` để xác thực với server. Nếu cần tạo token mới:

1. Đăng nhập Woodpecker tại `http://localhost:8000`
2. Vào **Settings → Agents → Add agent**
3. Copy token và cập nhật vào [docker-compose/woodpecker/docker-compose.yaml](docker-compose/woodpecker/docker-compose.yaml):

```yaml
WOODPECKER_AGENT_SECRET: <token mới>
```

4. Restart agent:

```bash
cd docker-compose/woodpecker
docker compose up -d woodpecker-agent
```

## Zot Registry — Auth & TLS

Zot được bật TLS (self-signed cert) và xác thực htpasswd.

**Thông tin đăng nhập mặc định:**

| Username | Password |
|----------|----------|
| `admin` | `admin@123` |

**Cấu trúc thư mục:**

```
docker-compose/zot/
├── config/config.json   # cấu hình Zot (TLS + auth)
├── certs/
│   ├── server.crt       # TLS certificate (10 năm, self-signed)
│   └── server.key       # TLS private key
├── auth/
│   └── htpasswd         # bcrypt password file
└── data/                # lưu trữ image layers
```

**Trust cert trên máy host** (cần thiết để `docker` CLI và browser chấp nhận):

```bash
sudo cp docker-compose/zot/certs/server.crt /usr/local/share/ca-certificates/zot.crt
sudo update-ca-certificates
sudo systemctl restart docker
```

Thêm vào `/etc/hosts`:

```
127.0.0.1 zot
```

**Login và push image:**

```bash
docker login zot:5000 -u admin -p admin@123

docker tag my-app:latest zot:5000/my-app:latest
docker push zot:5000/my-app:latest
```

**Thêm user mới:**

```bash
python3 -c "
import bcrypt
pw = b'matkhaumoi'
print('username:' + bcrypt.hashpw(pw, bcrypt.gensalt(12)).decode())
" >> docker-compose/zot/auth/htpasswd
```

Sau đó restart Zot: `docker compose restart zot`

**Push image từ Docker Hub lên Zot:**

```bash
docker login zot:5000 -u admin -p admin@123

docker pull redis:7-alpine
docker tag redis:7-alpine zot:5000/redis:7-alpine
docker push zot:5000/redis:7-alpine
```

> Zot được cấu hình với `"compat": ["docker2s2"]` để chấp nhận Docker Manifest Schema 2 từ Docker CLI. Nếu thiếu setting này sẽ gặp lỗi `manifest invalid` khi push.

## Gitea — Cấu hình Webhook

Gitea mặc định chặn webhook gọi đến IP nội bộ (private network). Cần thêm env sau vào Gitea để cho phép gọi đến `woodpecker-server`:

```yaml
GITEA__webhook__ALLOWED_HOST_LIST: woodpecker-server
```

Thiếu setting này sẽ gặp lỗi:

```
dial tcp 192.168.x.x:8000: webhook can only call allowed HTTP servers
(check your webhook.ALLOWED_HOST_LIST setting), deny 'woodpecker-server'
```

Sau khi restart Gitea, vào repo → **Settings → Webhooks → Recent Deliveries → Redeliver** để test lại mà không cần push commit mới.

## Lưu ý quan trọng

- `WOODPECKER_SERVER` phải trỏ đến **gRPC port `9000`**, không phải HTTP port `8000`
- `WOODPECKER_BACKEND_DOCKER_NETWORK: devops` bắt buộc phải có để pipeline container resolve được hostname `gitea`, `zot`
- Nếu server restart và volume bị xóa, agent token sẽ mất hiệu lực → cần tạo token mới

## Ví dụ Pipeline (.woodpecker.yaml)

```yaml
steps:
  - name: build
    image: alpine
    commands:
      - echo "Hello from Woodpecker!"

  - name: push
    image: plugins/docker
    settings:
      registry: zot:5000
      repo: zot:5000/my-app
      tags: latest
```

## Tắt hệ thống

```bash
cd docker-compose/woodpecker && docker compose down
cd ../gittea && docker compose down
cd ../zot && docker compose down
```
