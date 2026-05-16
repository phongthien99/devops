# Xây dựng hệ thống CI thực nghiệm dưới local với Gitea + Woodpecker CI

Bài viết này hướng dẫn cách dựng một hệ thống CI/CD hoàn chỉnh chạy hoàn toàn trên máy local, không phụ thuộc vào bất kỳ dịch vụ cloud nào. Chúng ta sẽ dùng **Gitea** làm Git server và **Woodpecker CI** làm CI/CD engine.

---

## Tại sao cần hệ thống CI local?

Khi làm việc với các dự án nội bộ hoặc cần thực nghiệm pipeline trước khi đưa lên production, việc có một hệ thống CI chạy local mang lại nhiều lợi ích:

- Không tốn chi phí cloud
- Dữ liệu không rời khỏi máy
- Tự do cấu hình, thử nghiệm mà không sợ ảnh hưởng hệ thống thật
- Hiểu sâu hơn cách CI/CD hoạt động bên dưới

---

## Kiến trúc tổng quan

```
┌─────────────┐     OAuth2 / Webhook     ┌──────────────────────┐
│    Gitea    │ ◄──────────────────────► │  Woodpecker Server   │
│   :3000     │                          │       :8000          │
└─────────────┘                          └──────────┬───────────┘
                                                    │ gRPC :9000
                                         ┌──────────▼───────────┐
                                         │  Woodpecker Agent    │
                                         │  (Docker backend)    │
                                         └──────────────────────┘
```

**Luồng hoạt động:**
1. Developer push code lên Gitea
2. Gitea gửi webhook đến Woodpecker Server
3. Woodpecker Server nhận webhook, tạo pipeline job
4. Woodpecker Agent nhận job qua gRPC, spin up Docker container để chạy các bước

---

## Yêu cầu

- Docker Engine
- Docker Compose v2
- Python 3 (để tạo htpasswd nếu cần)

---

## Bước 1 — Chuẩn bị network

Tất cả service cần giao tiếp với nhau qua một Docker network chung:

```bash
docker network create devops
```

---

## Bước 2 — Cài đặt Gitea

Gitea là một Git server nhẹ, tự host, giao diện tương tự GitHub.

**`docker-compose/gitea/docker-compose.yaml`:**

```yaml
services:
  gitea:
    image: gitea/gitea:latest
    container_name: gitea
    ports:
      - "3000:3000"
      - "2222:22"
    environment:
      USER_UID: 1000
      USER_GID: 1000
      GITEA__server__ROOT_URL: http://gitea:3000/
      GITEA__webhook__ALLOWED_HOST_LIST: woodpecker-server
    volumes:
      - ./gitea:/data
    networks:
      - devops

networks:
  devops:
    external: true
```

> **Lưu ý quan trọng:** `GITEA__webhook__ALLOWED_HOST_LIST: woodpecker-server` là bắt buộc. Mặc định Gitea chặn webhook gọi đến IP nội bộ. Thiếu dòng này sẽ gặp lỗi:
> ```
> dial tcp 192.168.x.x:8000: webhook can only call allowed HTTP servers,
> deny 'woodpecker-server'
> ```

Khởi động Gitea:

```bash
cd docker-compose/gitea
docker compose up -d
```

Truy cập `http://gitea:3000`, tạo tài khoản admin và hoàn tất setup lần đầu.

---

## Bước 3 — Tạo OAuth2 App trong Gitea

Woodpecker cần OAuth2 để xác thực người dùng qua Gitea.

1. Đăng nhập Gitea với tài khoản admin
2. Vào **Settings → Applications → Manage OAuth2 Applications**
3. Tạo application mới:
   - **Application Name:** `woodpecker`
   - **Redirect URI:** `http://woodpecker-server:8000/authorize`
4. Lưu lại **Client ID** và **Client Secret**

---

## Bước 4 — Cài đặt Woodpecker CI

Woodpecker CI gồm 2 thành phần:
- **Server**: web UI, API, nhận webhook từ Gitea
- **Agent**: thực thi pipeline job bằng Docker backend

**`docker-compose/woodpecker/docker-compose.yaml`:**

```yaml
services:
  woodpecker-server:
    image: woodpeckerci/woodpecker-server:v3.14.1
    container_name: woodpecker-server
    ports:
      - "8000:8000"
    environment:
      WOODPECKER_OPEN: "true"
      WOODPECKER_HOST: "http://woodpecker-server:8000"
      WOODPECKER_GITEA: "true"
      WOODPECKER_GITEA_URL: "http://gitea:3000"
      WOODPECKER_ADMIN: "admin"
      WOODPECKER_GITEA_CLIENT: "<client-id>"
      WOODPECKER_GITEA_SECRET: "<client-secret>"
      WOODPECKER_SECRET: "your-signing-secret"
    volumes:
      - woodpecker-server:/var/lib/woodpecker
    networks:
      - devops

  woodpecker-agent:
    image: woodpeckerci/woodpecker-agent:v3.14.1
    container_name: woodpecker-agent
    depends_on:
      - woodpecker-server
    environment:
      WOODPECKER_SERVER: woodpecker-server:9000
      WOODPECKER_AGENT_SECRET: "<agent-token>"
      WOODPECKER_MAX_WORKFLOWS: 1
      WOODPECKER_BACKEND_DOCKER_NETWORK: devops
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
    networks:
      - devops

volumes:
  woodpecker-server:

networks:
  devops:
    external: true
```

### Các điểm cấu hình quan trọng

| Biến | Giá trị | Lý do |
|------|---------|-------|
| `WOODPECKER_SERVER` | `woodpecker-server:9000` | Port **9000 là gRPC**, không phải 8000 (HTTP UI). Dùng sai port sẽ lỗi `http2: frame too large` |
| `WOODPECKER_BACKEND_DOCKER_NETWORK` | `devops` | Pipeline container cần cùng network để resolve hostname `gitea`, `zot`, v.v. Thiếu biến này pipeline không clone được repo |
| `WOODPECKER_AGENT_SECRET` | token từ UI | Khác với `WOODPECKER_SECRET` của server. Đây là token xác thực agent với server |

Khởi động server trước:

```bash
cd docker-compose/woodpecker
docker compose up -d woodpecker-server
```

---

## Bước 5 — Lấy Agent Token

Agent cần token để xác thực với server. Token này được server tạo ra và lưu trong database:

1. Truy cập `http://woodpecker-server:8000`
2. Đăng nhập bằng tài khoản Gitea (OAuth2)
3. Vào **Settings → Agents → Add agent**
4. Copy token, điền vào `WOODPECKER_AGENT_SECRET` trong docker-compose

Khởi động agent:

```bash
docker compose up -d woodpecker-agent
```

Kiểm tra agent đã kết nối thành công:

```bash
docker logs woodpecker-agent --tail 20
```

Log thành công trông như sau:

```json
{"level":"info","message":"Starting Woodpecker agent"}
{"level":"info","backend":"docker","platform":"linux/amd64","message":"starting Woodpecker agent"}
```

---

## Bước 6 — Cấu hình /etc/hosts

Vì các service dùng Docker hostname (`gitea`, `woodpecker-server`), cần thêm vào `/etc/hosts` trên máy host:

```bash
sudo sh -c 'echo "127.0.0.1 gitea" >> /etc/hosts'
sudo sh -c 'echo "127.0.0.1 woodpecker-server" >> /etc/hosts'
```

---

## Bước 7 — Tạo pipeline đầu tiên

Tạo repo trên Gitea, vào Woodpecker UI kích hoạt repo đó, sau đó thêm file pipeline:

**`.woodpecker/build.yaml`:**

```yaml
when:
  - event: [push, pull_request, tag, manual]

steps:
  - name: build
    image: golang:1.22-alpine
    commands:
      - CGO_ENABLED=0 GOOS=linux go build -o dist/app .
```

Push lên Gitea, Woodpecker sẽ tự động nhận webhook và chạy pipeline.

---

## Các lỗi thường gặp

### 1. Agent không kết nối được server

```
rpc error: code = Unavailable desc = invalid target address http://woodpecker-server:8000
```

**Nguyên nhân:** `WOODPECKER_SERVER` đang dùng URL (`http://...`) thay vì địa chỉ gRPC thuần.  
**Fix:** Đổi thành `woodpecker-server:9000`

---

### 2. Agent auth fail — deadline exceeded

```
rpc error: code = DeadlineExceeded desc = context deadline exceeded
```

**Nguyên nhân:** Server không phản hồi, thường do agent token hết hạn (server bị restart, volume bị xóa).  
**Fix:** Tạo lại agent token từ Woodpecker UI → Settings → Agents

---

### 3. Pipeline không clone được repo

```
fatal: unable to access 'http://gitea:3000/...': Failed to connect to gitea port 3000
```

**Nguyên nhân:** Pipeline container không thuộc network `devops`, không resolve được hostname `gitea`.  
**Fix:** Thêm `WOODPECKER_BACKEND_DOCKER_NETWORK: devops` vào agent

---

### 4. Webhook không trigger pipeline

```
dial tcp 192.168.x.x:8000: deny 'woodpecker-server'
```

**Nguyên nhân:** Gitea chặn webhook gọi đến IP nội bộ theo mặc định.  
**Fix:** Thêm `GITEA__webhook__ALLOWED_HOST_LIST: woodpecker-server` vào Gitea

---

## So sánh với GitLab

GitLab là lựa chọn phổ biến nhất cho self-hosted CI/CD. Vậy tại sao lại chọn Gitea + Woodpecker thay vì GitLab?

### Tài nguyên hệ thống

| | Gitea + Woodpecker | GitLab |
|--|-------------------|--------|
| RAM tối thiểu | ~215 MiB | ~4 GB |
| RAM khuyến nghị | ~512 MiB | ~8 GB |
| CPU | Rất thấp | Trung bình - cao |
| Dung lượng image | ~500 MB tổng | ~3 GB (gitlab-ce) |
| Thời gian khởi động | ~10 giây | ~3-5 phút |

GitLab chạy rất nhiều thành phần nội bộ (Puma, Sidekiq, PostgreSQL, Redis, Nginx, Gitaly...) ngay trong một container. Trên máy local 8GB RAM, GitLab có thể chiếm 4-6GB, gần như không còn tài nguyên cho việc khác.

---

### Độ phức tạp cấu hình

| | Gitea + Woodpecker | GitLab |
|--|-------------------|--------|
| Cấu hình ban đầu | Đơn giản, env vars | Phức tạp, `gitlab.rb` |
| Pipeline syntax | YAML đơn giản | YAML nhiều tính năng hơn |
| Tích hợp OAuth | Cần cấu hình thủ công | Tích hợp sẵn |
| Debug khi lỗi | Dễ, log rõ ràng | Khó hơn, nhiều service |

---

### Tính năng

| Tính năng | Gitea + Woodpecker | GitLab |
|-----------|-------------------|--------|
| Git hosting | ✅ | ✅ |
| CI/CD pipeline | ✅ | ✅ |
| Container Registry | ✅ (Zot riêng) | ✅ (tích hợp sẵn) |
| Issue tracking | ✅ (cơ bản) | ✅ (đầy đủ) |
| Merge Request review | ✅ | ✅ |
| Wiki | ✅ | ✅ |
| Auto DevOps | ❌ | ✅ |
| Security scanning | ❌ | ✅ (bản EE) |
| Pages | ❌ | ✅ |
| Package Registry | ❌ | ✅ |

---

### Khi nào nên chọn cái nào?

**Chọn Gitea + Woodpecker khi:**
- Máy local hoặc server yếu (< 4GB RAM)
- Chỉ cần Git + CI/CD cơ bản
- Muốn hệ thống nhẹ, khởi động nhanh, dễ debug
- Thực nghiệm, học cách CI/CD hoạt động
- Dự án nhỏ, team ít người

**Chọn GitLab khi:**
- Server đủ mạnh (>= 8GB RAM)
- Cần ecosystem đầy đủ (issue, wiki, pages, security scan...)
- Team lớn, cần phân quyền chi tiết
- Muốn một platform duy nhất quản lý toàn bộ vòng đời phần mềm
- Tích hợp Kubernetes, Auto DevOps

---

### Nhận xét thực tế

Gitea + Woodpecker phù hợp như một **"GitLab mini"** cho môi trường local hoặc server nhỏ. Stack này đủ dùng cho 80% nhu cầu CI/CD thông thường với chi phí tài nguyên chỉ bằng ~5% so với GitLab. Đánh đổi là thiếu một số tính năng enterprise và ecosystem không rộng bằng.

Nếu mục tiêu là **học và thực nghiệm**, Gitea + Woodpecker là lựa chọn tốt hơn vì kiến trúc tách biệt rõ ràng (Git server riêng, CI engine riêng) giúp hiểu từng thành phần hoạt động như thế nào, thay vì một monolith như GitLab che giấu tất cả bên trong.

---

## Tổng kết

Với khoảng **~215 MiB RAM** và **~1.3% CPU**, hệ thống hoạt động rất nhẹ và đủ dùng cho mục đích thực nghiệm:

| Service | RAM |
|---------|-----|
| Gitea | ~126 MiB |
| Zot Registry | ~48 MiB |
| Woodpecker Server | ~30 MiB |
| Woodpecker Agent | ~10 MiB |

Toàn bộ stack chạy offline, phù hợp để học cách CI/CD hoạt động, thử nghiệm pipeline phức tạp, hoặc làm nền tảng cho hệ thống internal trước khi scale lên môi trường thực.
