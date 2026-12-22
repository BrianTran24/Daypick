# Notifigrammer

Gom thông báo từ ZenTao và Discord vào một feed, dạng "An đã giao Bug #12 cho bạn trong Dự án A". Hệ thống chỉ lưu ai,
làm gì, đối tượng nào, ở đâu, lúc nào và con trỏ về nguồn. Tiêu đề bug và nội dung tin nhắn không được lưu.

Thiết kế: [notifigrammer-tdd.md](../../docs/system-design/notifigrammer-tdd.md). Connector TBChat chưa làm.

## Chạy trên máy (PowerShell)

Cần Go 1.27+ và Docker Desktop.

1. Khởi động PostgreSQL ở cổng 5434, để không trùng với `tms`:

   ```powershell
   docker run -d --name notifigrammer-postgres -e POSTGRES_USER=notifi -e POSTGRES_PASSWORD=notifi -e POSTGRES_DB=notifi -p 127.0.0.1:5434:5432 -v notifigrammer-pgdata:/var/lib/postgresql/data postgres:16
   ```

2. Build và đặt địa chỉ cơ sở dữ liệu:

   ```powershell
   go build -o notifigrammer.exe ./cmd/notifigrammer
   $env:DATABASE_URL = "postgres://notifi:notifi@localhost:5434/notifi?sslmode=disable"
   ```

3. Tạo người quản trị, cấp mã truy cập cho người đó, rồi chạy server:

   ```powershell
   .\notifigrammer.exe add-user -login an -name "An" -admin
   .\notifigrammer.exe token -login an
   .\notifigrammer.exe serve
   ```

4. Trong Daypick, bấm chuông, chọn **Kết nối máy chủ**, nhập `http://localhost:8090` và mã vừa cấp. Người quản trị thiết lập
   ZenTao và Discord ngay trong app. Sau đó mỗi người tự liên kết tài khoản của mình.

Thêm người khác bằng `add-user` (bỏ `-admin`) rồi `token`. Cần nhập nhiều người một lúc thì dùng `import-users -file users.csv`,
với các cột `login,name,locale,zentao,discord`. Cột `zentao` là tên đăng nhập, cột `discord` là ID dạng số.

Hoặc chạy cả server và cơ sở dữ liệu bằng `docker compose up -d --build`.

## Cấu hình

| Biến | Ý nghĩa |
| --- | --- |
| `DATABASE_URL` | Bắt buộc |
| `NOTIFI_ADDR` | Mặc định `:8090` |
| `NOTIFI_TIMEZONE` | Mặc định `Asia/Ho_Chi_Minh`. Dùng để gộp nhóm theo ngày |
| `NOTIFI_KEY_FILE` | Khoá mã hoá mật khẩu và mã bot, mặc định `~/.notifigrammer/secret.key`. Server tự tạo ở lần chạy đầu |
| `ZENTAO_WEBHOOK_SECRET` | Ít nhất 24 ký tự ngẫu nhiên. Để trống thì chỉ sync định kỳ |

`serve` có thêm `-sync-interval` (mặc định 2 phút) và `-retention-days` (mặc định 90).

Địa chỉ, tài khoản và phạm vi theo dõi của từng nguồn được nhập trong app và lưu ở cơ sở dữ liệu. Mật khẩu và mã bot được mã hoá,
API không bao giờ trả chúng về. Hãy sao lưu tệp khoá riêng với cơ sở dữ liệu, vì mất khoá thì phải nhập lại. Gỡ một nguồn, hoặc đổi địa chỉ
ZenTao, sẽ xoá thông báo và liên kết tài khoản của nguồn đó.

Khi chạy ngoài máy mình, hãy đặt server sau HTTPS vì app gửi mật khẩu qua kết nối này.

**ZenTao:** dùng tài khoản riêng, không phải admin, có quyền `company-dynamic` và `bug-view`. Muốn có thông báo nhanh hơn, tạo webhook trỏ tới `https://<máy chủ>/webhooks/zentao/<ZENTAO_WEBHOOK_SECRET>`, kiểu gửi đồng bộ.
Webhook chỉ báo có thay đổi và server không đọc nội dung của nó, nên hãy bỏ chọn `comment` và `text`. Nên giới hạn địa chỉ IP ở reverse proxy, và không ghi URL này vào log của proxy.

**Discord:** bot cần quyền View Channel và Read Message History ở các kênh đã chọn. Không cần bật Message Content Intent.

## API

Gửi `Authorization: Bearer <token>`.

| Endpoint | Việc |
| --- | --- |
| `GET /api/v1/notifications?limit=&cursor=&unread=true&locale=vi` | Các nhóm thông báo, mới nhất trước |
| `GET /api/v1/notifications/unread-count` | Số nhóm chưa đọc |
| `POST /api/v1/notifications/{id}/read` | Đánh dấu cả nhóm, tới `id` |
| `POST /api/v1/notifications/read-all` | Body `{"up_to_id": 123}` |
| `GET /api/v1/notifications/stream` | SSE: báo khi cần tải lại feed |
| `GET /api/v1/me` | Tên và quyền của người dùng |
| `GET /api/v1/sources` | Tình trạng từng nguồn và tài khoản đã liên kết |
| `PUT`, `DELETE /api/v1/sources/{type}/account` | Liên kết hoặc gỡ tài khoản của mình. Body `{"account", "password"}` |
| `POST /api/v1/sources/{type}/options` | Quản trị: thử kết nối và liệt kê sản phẩm hoặc kênh |
| `PUT`, `DELETE /api/v1/sources/{type}` | Quản trị: lưu hoặc gỡ nguồn |
| `GET /healthz` | Kiểm tra server và cơ sở dữ liệu |

`{type}` là `zentao` hoặc `discord`. Lỗi thiết lập có mã 422 kèm `code`, ví dụ `source_sign_in`.

`notifigrammer status` cho biết mỗi nguồn sync được hay đang lỗi gì.

## Kiểm thử

Test tích hợp tự tạo schema riêng và bị bỏ qua nếu thiếu biến này:

```powershell
$env:NOTIFI_TEST_DATABASE_URL = "postgres://notifi:notifi@localhost:5434/notifi?sslmode=disable"
go test ./...
```

## Chưa kiểm chứng với hệ thống thật

- **Liên kết Discord** chỉ kiểm tra ID có tồn tại, chưa chứng minh ID đó là của người nhập.
- **ZenTao:** đã chạy từ đầu đến cuối với image `easysoft/zentao:21.6.beta`. Chưa thử với ZenTao của công ty. Connector đọc
  nhật ký công ty (`company-dynamic`) ở dạng JSON, không phải API được công bố, nên cần thử lại trước khi nâng cấp ZenTao.
- **Discord:** mới chạy với server giả lập. Cần xác nhận bot vẫn nhận danh sách `mentions` khi không bật Message Content Intent.
