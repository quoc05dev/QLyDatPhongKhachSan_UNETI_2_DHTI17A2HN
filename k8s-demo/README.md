# Demo Kubernetes cho QLyDatPhongKhachSan trên máy ảo

> Cấu trúc thư mục `k8s-demo/`:
> - `00-secret.yaml` (gitignored, tạo từ `00-secret.yaml.example`) — password SA + connection string, KHÔNG commit
> - `00-grafana-secret.yaml` (gitignored, tạo từ `00-grafana-secret.yaml.example`) — password admin Grafana, KHÔNG commit
> - `manifests/01-mssql.yaml` — Namespace + headless Service + StatefulSet SQL Server (PVC 10Gi)
> - `manifests/02-web.yaml` — PVC DataProtection + Deployment + Service **NodePort 30444** (Ingress ĐÃ GỠ — host nginx 80/443 proxy thẳng vào NodePort)
> - `manifests/03-monitoring-namespace.yaml` — Namespace `monitoring`
> - `manifests/04-prometheus.yaml` — Prometheus (PVC 5Gi, retention 15d, ClusterIP 9090)
> - `manifests/05-exporters.yaml` — node-exporter (DaemonSet) + kube-state-metrics (+ RBAC)
> - `manifests/06-grafana.yaml` — Grafana (PVC 1Gi, dashboard provision, **NodePort 30300**)
> - `optional/03-cert-manager.yaml` — ClusterIssuer + Certificate Let's Encrypt (chỉ áp trên VPS đã cài cert-manager)
> - `argocd-app.yaml` — Application ArgoCD (apply thủ công 1 lần, sau đó GitOps tự chạy)

Thứ tự apply: `00` → `manifests/01` (SQL chạy trước) → `manifests/02` (web) → `optional/03` (cert).
Số tiền tố 00 < 01 < 02 để nếu dùng ArgoCD (sync theo bảng chữ cái) thì SQL luôn đi trước web.

---

## PHẦN A - LOCAL TRÊN MÁY ẢO (minikube, không cần domain thật)

Phù hợp máy ảo có **tối thiểu 8GB RAM** (SQL Server cần 2Gi request).

### A1. Cài minikube trên máy ảo Linux

```bash
curl -LO https://storage.googleapis.com/minikube/releases/latest/minikube-linux-amd64
sudo install minikube-linux-amd64 /usr/local/bin/minikube
```

Start cluster dùng Docker driver:

```bash
minikube start --driver=docker --cpus=4 --memory=8g --kubernetes-version=v1.31.0
```

Kích hoạt addon Ingress (thay cho ingress-nginx tự cài):

```bash
minikube addons enable ingress
```

### A2. Cần image GHCR pull được

Nếu image `ghcr.io/quoc05dev/...-web` là **public**, bỏ qua bước này.
Nếu là **private**, tạo pull secret rồi bỏ comment khối `imagePullSecrets` trong `manifests/02-web.yaml`:

```bash
kubectl create secret docker-registry ghcr-cred \
  --docker-server=ghcr.io \
  --docker-username=<github-username> \
  --docker-password=<github-PAT-token>
```

```yaml
      imagePullSecrets:
        - name: ghcr-cred
```

### A3. Apply manifests theo thứ tự

```bash
kubectl apply -f k8s-demo/00-secret.yaml
kubectl apply -f k8s-demo/manifests/01-mssql.yaml

# Đợi SQL sẵn sàng (1-3 phút)
kubectl -n k8s-hoteluneti get pods -w
# cho tới khi mssql-0 chạy "Running / Ready 1/1"

kubectl apply -f k8s-demo/manifests/02-web.yaml
kubectl -n k8s-hoteluneti get pods -w
# cho tới khi qldpkh-web-* "Running / Ready 1/1"
```

### A4. Kiểm tra logs & thử truy cập

```bash
# Log web, chú ý dòng "Da ap dung Migration cho database"
kubectl -n k8s-hoteluneti logs -l app=qldpkh-web -f

# Test /health từ trong cluster
kubectl -n k8s-hoteluneti run curl --rm -it --image=curlimages/curl \
  --restart=Never -- curl http://qldpkh-web:8080/health

# Test SQL
kubectl -n k8s-hoteluneti exec -it mssql-0 -- \
  /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa -P '<password>' \
  -Q "SELECT name FROM sys.databases"
```

### A5. Truy cập từ máy PC

Cách đơn giản nhất - **port-forward**:

```bash
kubectl -n k8s-hoteluneti port-forward svc/qldpkh-web 8080:8080 --address 0.0.0.0
```

Mở browser trên PC: `http://<IP_MAY_AO>:8080`

Cách qua Ingress (nếu muốn test domain ảo):

```bash
minikube tunnel          # hoặc cấu hình Minikube IP
```

Thêm vào `/etc/hosts` trên PC:

```
<IP_MAY_AO>  uhotel.click
```

Browser truy cập `https://uhotel.click` (với HTTPS cert tự ký, chọn "Continue" để tiếp tục).

---

## PHẦN B - VPS THẬT (uhotel.click + TLS thật ruột)

Phù hợp VPS có domain `uhotel.click` đã trỏ A record về IP của VPS.

### B1. Cài Kubernetes nhẹ (k3s)

```bash
curl -sfL https://get.k3s.io | sh -
# Kiểm tra:
sudo kubectl get nodes
```

Cài ingress-nginx + cert-manager:

```bash
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo update
helm install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace

kubectl apply -f https://github.com/cert-manager/cert-manager/releases/latest/download/cert-manager.yaml
kubectl -n cert-manager get pods -w   # cho tới khi Running
```

Nếu image GHCR là private, tạo pull secret (thay bằng PAT của bạn):

```bash
kubectl create ns k8s-hoteluneti
kubectl -n k8s-hoteluneti create secret docker-registry ghcr-cred \
  --docker-server=ghcr.io \
  --docker-username=<github-username> \
  --docker-password=<github-PAT-token>
# rồi bỏ comment imagePullSecrets trong k8s-demo/manifests/02-web.yaml
```

### B2. Cài app QLyDatPhong

```bash
kubectl apply -f k8s-demo/00-secret.yaml
kubectl apply -f k8s-demo/manifests/01-mssql.yaml
kubectl -n k8s-hoteluneti get pods -w   # đợi mssql-0 sẵn sàng

kubectl apply -f k8s-demo/manifests/02-web.yaml
kubectl apply -f k8s-demo/optional/03-cert-manager.yaml
```

### B3. Đợi TLS được cấp

```bash
kubectl -n k8s-hoteluneti get certificate -w
# READY=True sau 1-3 phút, nếu False:
kubectl -n k8s-hoteluneti describe certificate uhotel-tls
kubectl -n cert-manager logs deploy/cert-manager
```

Mở browser:

```
https://uhotel.click
```

### B4. Lệnh kiểm tra thường dùng

| Lệnh | Mục đích |
|---|---|
| `kubectl -n k8s-hoteluneti get all` | Xem toàn bộ resource của namespace |
| `kubectl -n k8s-hoteluneti logs -l app=qldpkh-web -f` | Log web, kiểm tra "Da ap dung Migration" |
| `kubectl -n k8s-hoteluneti get pv,pvc` | Volume SQL đã bind 10Gi |
| `kubectl -n k8s-hoteluneti get ingress` | Ingress + host + TLS secret |
| `kubectl -n k8s-hoteluneti get certificate` | TLS đã cấp READY=True? |
| `kubectl -n k8s-hoteluneti get events --sort-by=.lastTimestamp` | Sự kiện gần nhất, debug Pending/CrashLoop |

### B5. Thao tác thay đổi

```bash
# Sau khi sửa yaml:
kubectl apply -f k8s-demo/manifests/02-web.yaml
kubectl -n k8s-hoteluneti rollout restart deploy/qldpkh-web

# Cập nhật image mới:
kubectl -n k8s-hoteluneti set image deploy/qldpkh-web \
  web=ghcr.io/quoc05dev/qlydatphongkhachsan_uneti_2_dhti17a2hn-web:<tag-moi>

# Rollback nếu deploy mới lỗi:
kubectl -n k8s-hoteluneti rollout undo deploy/qldpkh-web
```

### B6. Dọn dẹp khi muốn xóa sạch

```bash
kubectl delete namespace k8s-hoteluneti
kubectl delete clusterissuer letsencrypt-prod
```

---

## PHẦN C - GITOPS VỚI ARGocd

Đã setup ArgoCD trên VPS (namespace `argocd`, UI qua port-forward/NodePort). Mọi thay đổi manifest giờ đi qua Git.

### C1. Bước 1 lần duy nhất — tạo secret + apply Application

```bash
# 1. Secret không có trên Git (đúng thiết kế) — tạo tay:
kubectl apply -f k8s-demo/00-secret.yaml

# 2. Đăng ký Application (giờ Push lên main là ArgoCD tự sync các file trong k8s-demo/manifests)
kubectl -n argocd apply -f k8s-demo/argocd-app.yaml

# 3. Kiểm tra
argocd app list
# hoặc trong UI: App qldpkh-demo
```

Từ giờ: **sửa yaml → commit → push → ArgoCD tự sync** (retry 5 lần x30s nếu web đợi SQL).

### C2. Pipeline update image mới

1. Giờ GitHub Actions build image mới (tag mới hoặc tag `main` mới nhất).
2. Sửa `k8s-demo/manifests/02-web.yaml` đổi tag image.
3. Commit + push → ArgoCD tự rollout.

### C3. Lệnh ArgoCD hàng ngày

```bash
argocd app list                         # các Application
argocd app get qldpkh-demo              # trạng thái sync + health
argocd app sync qldpkh-demo             # sync ngay (không đợi tự động)
argocd app history qldpkh-demo          # lịch sử deploy
argocd app rollback qldpkh-demo <id>    # rollback về revision cũ
argocd app diffs qldpkh-demo            # so sánh Git vs cluster (diffs)
```

Trong UI: click `qldpkh-demo` → tab `Sync Status` để xem tree của resource đã sync, học/log gì cần patched.

### C4. Lưu ý & thứ tự mount resources

- ArgoCD sync **theo bảng chữ cái tên file** trong path `manifests/`: `01-mssql.yaml` chạy trước `02-web.yaml` → SQL luôn đi trước.
- `prune=false` - Khách khác xóa file thì resource vẫn còn ở cluster (an toàn khi đổi tên file, tránh mất DB clusterState).
- `selfHeal=true` - nếu ai kubectl tay chỉnh cluster, ArgoCD tự kéo về đúng cấu hình trong Git.

---

## PHẦN D - MONITORING (Prometheus + Grafana)

### D0. Kiến trúc

```
Prometheus (ns monitoring, ClusterIP 9090)
  ├── scrape qldpkh-web.k8s-hoteluneti.svc.cluster.local:8080/metrics
  ├── scrape node-exporter.monitoring:9100          (CPU/RAM/disk node)
  ├── scrape kube-state-metrics.monitoring:8080     (pod/deploy/PVC)
  └── scrape chính nó (localhost:9090)

Grafana (ns monitoring, NodePort 30300)
  └── datasource "Prometheus" + dashboard "QLyDatPhong - ASP.NET Core" (tự provision)
```

App xuất `/metrics` bằng `prometheus-net` (xem `Program.cs`: `UseHttpMetrics` + `MapMetrics`).
Các metric chính: `http_requests_received_total`, `http_request_duration_seconds_bucket`,
`http_requests_in_progress`, `process_cpu_seconds_total`, `process_working_set_bytes`,
`system_runtime_*`, metric EF Core.

> `AllowedHosts` của web đã bổ sung `qldpkh-web` + FQDN Service. Thiếu 2 host này,
> HostFiltering trả **400** và target Prometheus luôn DOWN.

### D1. Deploy

```bash
# 1. Push manifests lên main -> ArgoCD tự sync (namespace monitoring + Prometheus + exporters + Grafana)
git add k8s-demo/manifests/03-monitoring-namespace.yaml \
        k8s-demo/manifests/04-prometheus.yaml \
        k8s-demo/manifests/05-exporters.yaml \
        k8s-demo/manifests/06-grafana.yaml
git commit -m "feat(monitoring): Prometheus + Grafana + node/kube-state exporters"
git push

# 2. Grafana cần Secret (không commit). Tạo file từ example rồi đổi mật khẩu mạnh:
cp k8s-demo/00-grafana-secret.yaml.example k8s-demo/00-grafana-secret.yaml
# sửa admin-password trong file, rồi:
kubectl apply -f k8s-demo/00-grafana-secret.yaml

# 3. Kiểm tra
kubectl -n monitoring get pods
kubectl -n monitoring get pvc
```

Pod Grafana có thể đứng `CreateContainerConfigError` vài giây trước khi Secret được
apply — kubelet tự thử lại, không cần restart.

### D2. Kiểm tra Prometheus

```bash
kubectl -n monitoring port-forward svc/prometheus 9090:9090
# Mở http://localhost:9090/targets -> cả 4 job phải UP
# Thử query: rate(http_requests_received_total{job="qldpkh-web"}[1m])
```

### D3. Truy cập Grafana

- URL: `http://<IP-VPS>:30300`
- User: `admin` — mật khẩu: trong `00-grafana-secret.yaml`
- Dashboard `QLyDatPhong - ASP.NET Core` nằm trong folder `QLyDatPhong` (tự có sau khi sync).
- Muốn thêm dashboard hạ tầng: **Dashboards → New → Import** → nhập ID
  `1860` (Node Exporter Full) hoặc `15759` (Kubernetes views). Dashboard import tay
  được lưu trong PVC nên không mất khi restart.

**Firewall (bắt buộc — NodePort là HTTP thô, không qua Cloudflare/TLS):**

```bash
# chỉ mở cho IP tin cậy, KHÔNG mở 0.0.0.0/0
sudo ufw allow from <IP-CUA-BAN> to any port 30300 proto tcp
# hoặc dùng SSH tunnel thay vì mở port:
ssh -L 30300:127.0.0.1:30300 <user>@<IP-VPS>
```

### D4. Bảo mật

- `/metrics` đã bị chặn ở nginx host (`location = /metrics { return 404; }` trong
  `deploy/setup-nginx.sh`) — Prometheus scrape nội bộ nên không ảnh hưởng.
  **Phải chạy lại `sudo bash deploy/setup-nginx.sh` trên VPS** để block có hiệu lực.
- Prometheus chỉ `ClusterIP`, không public. Chỉ Grafana mở NodePort + firewall.
- Grafana: tắt đăng ký (`GF_USERS_ALLOW_SIGN_UP=false`), tắt anonymous.
- Không commit `00-grafana-secret.yaml` (đã có trong `.gitignore`).

### D5. Rollback / dọn dẹp

`prune=false` nên ArgoCD **không tự xóa**; phải xóa tay theo thứ tự ngược:

```bash
kubectl delete -f k8s-demo/manifests/06-grafana.yaml
kubectl delete -f k8s-demo/manifests/05-exporters.yaml
kubectl delete -f k8s-demo/manifests/04-prometheus.yaml
kubectl delete -f k8s-demo/manifests/03-monitoring-namespace.yaml
```

Lưu ý: xóa PVC (`prometheus-data`, `grafana-data`) mới mất dữ liệu lịch sử.

### D6. Đo tải cục bộ (lấy số liệu PSO)

Không cần Prometheus/Grafana để lấy số liệu: chạy app local rồi dùng
`do-luong/Do-Luong.ps1` (quét nhiều mức concurrency, ghi CSV theo từng giây:
rps, avg/p95 latency, CPU, RAM, threads).

```powershell
pwsh -File do-luong/Do-Luong.ps1 -Url http://localhost:5045/ -Levels 1,5,10,20,50 -Rounds 30
```

---

## Các lỗi thường gặp

| Triệu chứng | Nguyên nhân | Cách xử lý |
|---|---|---|
| `ImagePullBackOff` | GHCR private → không pull được | Thêm `imagePullSecrets` hoặc dùng tag public |
| mssql `OOMKilled` (CrashLoopBackOff, exit 137) | Máy ảo / node hết RAM | Trả VM có ít nhất 6GB, hoặc giảm `limits.memory` xuống 2Gi |
| mssql log `Failed to initialize, exiting` (exit 18) | Password SA không đạt yêu cầu cường độ | Đổi trong `00-secret.yaml`, re-apply; nếu PVC đã init password cũ → delete PVC để init lại |
| Web restart loop + log `Failed to connect` | SQL chưa sẵn sàng khi web khởi động | `kubectl rollout restart deploy/qldpkh-web` sau khi SQL Ready |
| Deployment `Pending` | Node không đủ CPU/memory | `kubectl describe pod <name>` để xem lý do cụ thể |
| Certificate `ready=False` lâu | DNS chưa trỏ về Node/LB, hoặc firewall chặn port 80 | `dig uhotel.click`, mở 80/443 |
| Browser mở https nhưng "certificate invalid" | Cert chưa cấp hoặc cert-manager chưa cài | `kubectl get certificate -A`, cài lại cert-manager |
| ArgoCD app `OutOfSync` sau khi kubectl tay | Có người sửa cluster ngoài Git | Đúng logic với `selfHeal=true`, sẽ tự đồng bộ về Git trong vài giây |
| ArgoCD `ComparisonError Unknown apiVersion cert-manager.io/v1` | Application trỏ nhầm path (đã gồm `optional/03-cert-manager.yaml`) | Path phải là `k8s-demo/manifests`, cert-manager apply tay riêng |
| Prometheus target `qldpkh-web` DOWN, HTTP **400** | Thiếu FQDN Service trong `AllowedHosts` | Thêm `qldpkh-web.k8s-hoteluneti.svc.cluster.local` (đã có trong `02-web.yaml`) rồi rollout restart web |
| Grafana `CreateContainerConfigError` | Chưa apply Secret `grafana-admin` | `kubectl apply -f k8s-demo/00-grafana-secret.yaml` (kubelet tự thử lại) |
| Prometheus `CrashLoopBackOff` + log `permission denied` | PVC local-path không ghi được | Kiểm tra `fsGroup: 65534` và quyền thư mục PV; xóa PVC để provision lại |
| Grafana không thấy dashboard | ConfigMap dashboard lỗi JSON | `kubectl -n monitoring logs deploy/grafana | grep -i provision` |

---

## Lưu ý quan trọng

1. **`00-secret.yaml` KHÔNG commit** - đã được đưa vào `.gitignore`. Password chỉ tồn tại trên máy. Khi dùng ArgoCD phải apply tay secret 1 lần (xem C1).
2. **App chạy HTTP trong cluster (8080), HTTPS do host nginx (80/443) lo** — host nginx `proxy_pass` vào Service NodePort 30444 (`PROXY_TARGET` trong `.env` trên server, xem `deploy/setup-nginx.sh`). Cloudflare SSL mode phải là **Full (strict)**.
3. **SQL của StatefulSet** volume PVC giữ nguyên khi pod restart, chỉ bị mất khi `kubectl delete pvc`.
4. **Chỉ deploy với 1 replica SQL** (Developer free edition giới hạn 10GB/data instance).
5. **Sau khi deploy, app tự chạy Migration**; seed mặc định TẮT. Nếu cần dữ liệu demo, đặt `SeedSampleData=true` và thêm key `seed-admin-password` (mật khẩu mạnh) vào secret `qldpkh-secrets` — chỉ seed khi DB còn trống.
6. **Pipeline CD (`.github/workflows/deploy.yml`)**: CI gate → build GHCR → SSH `kubectl set image` → **commit-back image digest** vào `02-web.yaml` (`[skip ci]`). Git luôn khớp cluster nên mọi lần ArgoCD sync đều no-op trên image. Lưu ý: `ignoreDifferences` KHÔNG chặn selfHeal — commit-back là cơ chế chính giữ 2 nguồn không ghi đè nhau.
