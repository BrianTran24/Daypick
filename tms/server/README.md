# Daypick TMS – máy chủ quản lý bản dịch

Hệ thống quản lý bản dịch (TMS) cho `flutter_clean`, viết bằng Go, dữ liệu trong PostgreSQL, có giao
diện web tiếng Việt cho **phiên dịch viên** và **người vận hành**.

## Tính năng

- **Chuỗi và bản gốc**: mỗi khoá (`signInToGithub`) có bản gốc tiếng Anh. Mỗi lần bản gốc đổi tạo
  **phiên bản nguồn** mới (v1, v2, …); bản dịch làm từ nguồn cũ được đánh dấu *Nguồn đã đổi*.
- **Phiên bản bản dịch tự tăng**: mỗi lần lưu một nội dung khác tạo phiên bản kế tiếp cho cặp
  khoá + ngôn ngữ. Lưu lại đúng nội dung cũ không tạo phiên bản mới.
- **Ràng buộc dịch** cho từng khoá: số ký tự tối thiểu / tối đa (ví dụ *tối thiểu 4, tối đa 20*),
  số dòng tối đa, mẫu regex. Đặt chung cho mọi ngôn ngữ hoặc riêng một ngôn ngữ (riêng ghi đè chung).
  Số ký tự đếm theo ký tự người đọc thấy, **không tính biến** `{tên}`. Bản dịch vi phạm hoặc thiếu
  biến bị từ chối khi lưu; trình duyệt đếm và báo lỗi ngay khi gõ.
- **Duyệt**: phiên dịch viên lưu → *Chờ duyệt*; người vận hành lưu → *Đã duyệt* ngay. Người vận hành
  duyệt hoặc trả lại (bắt buộc ghi lý do). Khi duyệt, ràng buộc hiện tại được kiểm tra lại.
- **Phát hành**: tạo bản cho một phiên bản app (`1.2.0`), xem trước, rồi **Phân phối**. Khi phân phối,
  bản gốc hiện tại và bản dịch *đã duyệt* mới nhất của mỗi ngôn ngữ được cố định vào bản đó. Mỗi
  phiên bản nguồn và bản dịch hiển thị **đã được phân phối trong những phiên bản app nào**. Nếu
  một bản dịch đã duyệt vi phạm ràng buộc hiện tại, việc phân phối bị chặn.
- **Xuất ARB** theo từng bản đã phân phối (từng tệp hoặc `.zip` có `l10n.yaml` cho `flutter gen-l10n`),
  kèm tệp dự phòng chỉ có mã ngôn ngữ như `app_zh.arb` mà gen-l10n yêu cầu.
- **Nhập ARB** (bản gốc hoặc bản dịch) từ giao diện hoặc dòng lệnh; đọc `x-constraints` và `x-source`.
- **Người dùng và vai trò**: Quản trị (mọi thứ, kể cả người dùng), Vận hành (bản gốc, ràng buộc,
  duyệt, phát hành), Phiên dịch viên (chỉ các ngôn ngữ được giao). Nhật ký ghi mọi thay đổi.

## Chạy trên máy (Windows, PowerShell)

Cần Go 1.27+ và Docker Desktop.

1. Khởi động PostgreSQL (một lần; các lần sau chỉ cần `docker start tms-postgres`):

   ```powershell
   docker run -d --name tms-postgres -e POSTGRES_USER=tms -e POSTGRES_PASSWORD=tms -e POSTGRES_DB=tms -p 5432:5432 -v tms-pgdata:/var/lib/postgresql/data postgres:16
   ```

2. Build và nhập catalog `..\catalog\app_*.arb` (tạo dự án `daypick`, nguồn `en`; `zh_Hans`,
   `zh_Hant` được duyệt sẵn, `vi` ở trạng thái chờ duyệt):

   ```powershell
   cd D:\opensource\Daypick\tms\server
   go build -o tms.exe ./cmd/tms
   $env:DATABASE_URL = "postgres://tms:tms@localhost:5432/tms?sslmode=disable"
   .\tms.exe import
   ```

3. Chạy server. Lần đầu, khi chưa có người dùng, `TMS_ADMIN_EMAIL` / `TMS_ADMIN_PASSWORD` tạo tài
   khoản quản trị:

   ```powershell
   $env:TMS_ADMIN_EMAIL = "admin@daypick.local"
   $env:TMS_ADMIN_PASSWORD = "mat-khau-cua-ban"
   .\tms.exe serve
   ```

   Mở <http://localhost:8080>, đăng nhập, rồi đổi mật khẩu ở trang **Tài khoản**.

## Chạy bằng Docker Compose

```powershell
cd D:\opensource\Daypick\tms\server
docker compose up -d --build
docker compose run --rm app import -dir /catalog -config /tms.json
```

Tài khoản quản trị mặc định lấy từ `TMS_ADMIN_EMAIL` / `TMS_ADMIN_PASSWORD` (xem `docker-compose.yml`);
hãy đặt mật khẩu riêng trước khi dùng thật. Khi chạy sau HTTPS, đặt `TMS_SECURE_COOKIES=1`.

## Lệnh

| Lệnh | Việc |
| --- | --- |
| `tms serve` | Chạy giao diện web. Biến: `DATABASE_URL`, `TMS_ADDR` (mặc định `:8080`), `TMS_ADMIN_EMAIL`, `TMS_ADMIN_PASSWORD`, `TMS_SECURE_COOKIES` |
| `tms migrate` | Tạo / cập nhật cấu trúc CSDL (serve và các lệnh khác cũng tự chạy) |
| `tms create-user -email a@b.c -name "Lan" -password ... -role translator -locales vi` | Thêm người dùng |
| `tms import [-dir ..\catalog] [-approve=true] [-pending vi] [-archive-missing]` | Tạo dự án và nhập `app_<locale>.arb`; nhập lại chỉ tạo phiên bản cho nội dung đã đổi |
| `tms export -release 1.0.0 -out l10n` | Ghi các tệp ARB của một bản đã phân phối |

## Ràng buộc trong tệp ARB

```json
"saveChanges": "Save changes",
"@saveChanges": {
  "x-constraints": { "minLength": 4, "maxLength": 20, "maxLines": 1, "pattern": "[^!]*" }
}
```

Trong tệp bản gốc đây là ràng buộc chung; trong tệp bản dịch là ràng buộc riêng của ngôn ngữ đó.

## Kiểm thử

```powershell
docker exec tms-postgres psql -U tms -c "CREATE DATABASE tms_test"
$env:TMS_TEST_DATABASE_URL = "postgres://tms:tms@localhost:5432/tms_test?sslmode=disable"
go test ./...
```

Không đặt `TMS_TEST_DATABASE_URL` thì các kiểm thử tích hợp được bỏ qua. Mỗi gói dùng một schema riêng
(`tms_service_test`, `tms_web_test`) và xoá đi tạo lại mỗi lần chạy.

## Cấu trúc

| Thư mục | Nội dung |
| --- | --- |
| `cmd/tms` | Dòng lệnh: serve, migrate, create-user, import, export |
| `internal/tms` | Quy tắc thuần: vai trò, trạng thái, biến, ràng buộc, đọc/ghi ARB |
| `internal/store` | Kết nối PostgreSQL (pgx v5) và migration (`migrations/*.sql`, khoá advisory) |
| `internal/service` | Nghiệp vụ: đăng nhập, phiên bản, duyệt, ràng buộc, phát hành, nhập/xuất |
| `internal/web` | Giao diện web (html/template, CSRF, CSP `script-src 'self'`), `templates/`, `static/` |
