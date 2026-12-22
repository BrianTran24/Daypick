# Notifigrammer

Gom thông báo từ ZenTao và Discord vào một feed, dạng "An đã giao Bug #12 cho bạn trong Dự án A". Hệ thống chỉ lưu ai,
làm gì, đối tượng nào, ở đâu, lúc nào và con trỏ về nguồn. Tiêu đề bug và nội dung tin nhắn không được lưu.

Thiết kế: [notifigrammer-tdd.md](../../docs/system-design/notifigrammer-tdd.md). Connector TBChat chưa làm.

## Chạy trên máy (PowerShell)

Cần Go 1.27+ và Docker Desktop.

1. Khởi động PostgreSQL ở cổng 5433, để không trùng với `tms`:

   ```powershell
   docker run -d --name notifigrammer-postgres -e POSTGRES_USER=notifi -e POSTGRES_PASSWORD=notifi -e POSTGRES_DB=notifi -p 127.0.0.1:5433:5432 -v notifigrammer-pgdata:/var/lib/postgresql/data postgres:16
   ```

2. Build và đặt địa chỉ cơ sở dữ liệu:

   ```powershell
   go build -o notifigrammer.exe ./cmd/notifigrammer
   $env:DATABASE_URL = "postgres://notifi:notifi@localhost:5433/notifi?sslmode=disable"
   ```

3. Tạo `users.csv` để nối tài khoản của mỗi người ở từng nguồn. Cột `zentao` là tên đăng nhập, cột `discord` là ID dạng số:

   ```csv
   login,name,locale,zentao,discord
   an,An,vi,an.nguyen,123456789012345678
   ```

   ```powershell
   .\notifigrammer.exe import-users -file users.csv
   ```

4. Cấp token cho người dùng, rồi chạy server:

   ```powershell
   .\notifigrammer.exe token -login an
   .\notifigrammer.exe serve
   ```

Hoặc chạy cả server và cơ sở dữ liệu bằng `docker compose up -d --build`.

## Cấu hình

| Biến | Ý nghĩa |
| --- | --- |
| `DATABASE_URL` | Bắt buộc |
| `NOTIFI_ADDR` | Mặc định `:8090` |
| `NOTIFI_TIMEZONE` | Mặc định `Asia/Ho_Chi_Minh`. Dùng để gộp nhóm theo ngày |
| `ZENTAO_URL`, `ZENTAO_ACCOUNT`, `ZENTAO_PASSWORD` | Tài khoản riêng, không phải admin, có quyền `company-dynamic` và `bug-view` |
| `ZENTAO_PRODUCTS` | ID sản phẩm cần theo dõi, cách nhau bằng dấu phẩy |
| `ZENTAO_TIMEZONE` | Múi giờ trong cấu hình ZenTao, mặc định `Asia/Shanghai` như ZenTao |
| `ZENTAO_WEBHOOK_SECRET` | Ít nhất 24 ký tự ngẫu nhiên. Để trống thì chỉ sync định kỳ |
| `DISCORD_BOT_TOKEN`, `DISCORD_CHANNELS` | Token bot và ID các kênh cần theo dõi |

Nguồn nào không được cấu hình thì không chạy. `serve` có thêm `-sync-interval` (mặc định 2 phút) và `-retention-days` (mặc định 90).

**ZenTao:** tạo webhook trỏ tới `https://<máy chủ>/webhooks/zentao/<ZENTAO_WEBHOOK_SECRET>`, kiểu gửi đồng bộ.
Webhook chỉ báo có thay đổi và server không đọc nội dung của nó, nên hãy bỏ chọn `comment` và `text`. Nên giới hạn địa chỉ IP ở reverse proxy, và không ghi URL này vào log của proxy.

**Discord:** bot cần quyền View Channel và Read Message History ở các kênh đã chọn. Không cần bật Message Content Intent.

## API

Gửi `Authorization: Bearer <token>`.

| Endpoint | Việc |
| --- | --- |
| `GET /api/v1/notifications?limit=&cursor=&unread=true` | Các nhóm thông báo, mới nhất trước |
| `GET /api/v1/notifications/unread-count` | Số nhóm chưa đọc |
| `POST /api/v1/notifications/{id}/read` | Đánh dấu cả nhóm, tới `id` |
| `POST /api/v1/notifications/read-all` | Body `{"up_to_id": 123}` |
| `GET /api/v1/notifications/stream` | SSE: báo khi cần tải lại feed |
| `GET /healthz` | Kiểm tra server và cơ sở dữ liệu |

`notifigrammer status` cho biết mỗi nguồn sync được hay đang lỗi gì.

## Kiểm thử

Test tích hợp tự tạo schema riêng và bị bỏ qua nếu thiếu biến này:

```powershell
$env:NOTIFI_TEST_DATABASE_URL = "postgres://notifi:notifi@localhost:5433/notifi?sslmode=disable"
go test ./...
```

## Chưa kiểm chứng với hệ thống thật

- **ZenTao:** đã chạy từ đầu đến cuối với image `easysoft/zentao:21.6.beta`. Chưa thử với ZenTao của công ty. Connector đọc
  nhật ký công ty (`company-dynamic`) ở dạng JSON, không phải API được công bố, nên cần thử lại trước khi nâng cấp ZenTao.
- **Discord:** mới chạy với server giả lập. Cần xác nhận bot vẫn nhận danh sách `mentions` khi không bật Message Content Intent.
