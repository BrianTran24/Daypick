# TDD: Hệ thống Notifigrammer

Thiết kế kỹ thuật cho [RFC-2026-014](<RFC_ Chiến lược & Kiến trúc Hệ thống Notifigrammer.pdf>), theo Phương án A
(Zero-Content Grammar Engine, Go + PostgreSQL). Trạng thái: bản nháp 3, 22/12/2026.

Notifigrammer là một mục lục thông báo: mỗi dòng cho biết ai làm gì, với đối tượng nào, ở đâu, lúc nào,
kèm con trỏ về hệ thống nguồn. Nội dung thật luôn nằm ở nguồn.

**Phạm vi MVP (Brian chốt 22/12/2026):** hai nguồn ZenTao và Discord, tạm bỏ qua connector TBChat. Mã nguồn nằm trong thư mục
`notifigrammer/server` của repo Daypick, ngang hàng với `tms/` và `flutter_clean/`.

**Đã chạy được:** connector ZenTao (chỉ bug) và Discord, gộp nhóm, câu ba ngôn ngữ, API feed, đánh dấu đã đọc, SSE. Phần ZenTao đã chạy
từ đầu đến cuối với một ZenTao ALM 21.6.beta thật (mục 4.2). **Chưa có:** giao diện, đăng nhập chính thức (tạm dùng token cấp từ dòng
lệnh), `/metrics`, đối soát, cảnh báo, cờ bật theo từng người, task và story của ZenTao. Discord mới chạy với server giả lập.

## 1. Những điểm cần chỉnh so với RFC

Khi đi vào chi tiết, tôi thấy chín chỗ RFC còn thiếu hoặc không khớp. Bản thiết kế này dùng cách xử lý ở cột phải.

| # | Vấn đề trong RFC | Cách xử lý |
| --- | --- | --- |
| 1 | Discord được xếp vào nhóm nhận webhook, nhưng tin nhắn thường trong server chỉ đến qua Gateway (WebSocket) [1][2] | Connector Discord là một bot giữ kết nối Gateway |
| 2 | Webhook loại tùy chỉnh của ZenTao không có người nhận hay ID của action [5], nên không thể chống trùng với sync | Webhook ZenTao chỉ là tín hiệu "có thay đổi", dùng để chạy sync ngay. Chỉ sync tạo thông báo (mục 4.2) |
| 3 | Bắt buộc chữ ký số trên mọi webhook, nhưng ZenTao chỉ ký cho DingTalk và Feishu, không ký webhook tùy chỉnh [5] | URL chứa chuỗi bí mật và giới hạn IP. Request giả chỉ gây thêm một lần sync, không tạo được thông báo |
| 4 | Không có bảng ánh xạ tài khoản ZenTao / TBChat / Discord sang một người dùng | Thêm bảng `users` và `source_identities` |
| 5 | `webhook_events` lưu payload thô 24–48 giờ, tức là vẫn lưu nội dung | MVP không cần bảng này: webhook ZenTao chỉ hẹn giờ sync, Discord không dùng webhook. Khi thêm nguồn gửi dữ liệu thật qua webhook (như TBChat) mới tạo bảng, với payload đã mã hóa |
| 6 | `object_label` có thể chứa tiêu đề bug, mà tiêu đề cũng là nội dung | Nhãn chỉ gồm loại và mã, ví dụ `Bug #1234` |
| 7 | Phân mảnh theo thời gian không giữ được `UNIQUE (source_type, recipient_id, external_id)`, vì PostgreSQL buộc ràng buộc unique phải chứa khóa phân mảnh [4] | Khi cần, phân mảnh HASH theo `recipient_id` |
| 8 | "Vài nghìn thông báo/phút" và ngưỡng 50 triệu bản ghi không khớp nhau: 3.000/phút chạy liên tục là 4,3 triệu/ngày, chạm ngưỡng sau khoảng 12 ngày | Coi vài nghìn/phút là tải đỉnh. Đo lượng thật mỗi ngày trong Phase 1 rồi chốt ngưỡng và thời hạn lưu |
| 9 | Phase 1 cần đo tỷ lệ mất webhook, nhưng Scheduled Sync đến Phase 2 mới bật | Đưa sync lên Phase 1. Không có sync thì không có gì để đối chiếu |

## 2. Kiến trúc tổng thể

```mermaid
flowchart LR
  Z[ZenTao] -->|webhook báo thay đổi| W
  D[Discord Gateway] -->|WebSocket| G

  subgraph N[Notifigrammer - một binary Go]
    W[Webhook receiver]
    G[Discord listener]
    S[Sync scheduler]
    I[Ingest]
    A[API và SSE]
  end

  W -->|yêu cầu sync ngay| K[(sync_cursors)]
  K --> S
  S -->|đọc nhật ký hoạt động| Z
  S -->|đọc API bù sự kiện| D
  S --> I
  G --> I
  I --> DB[(notifications)]
  DB -->|LISTEN / NOTIFY| A
  A -->|feed và SSE| C[Client Web]
  C -.->|mở target_ref| Z
  C -.->|mở target_ref| D
```

Mọi đường nạp đều đi qua một hàm `Ingest`. Đây là nơi duy nhất ghi vào `notifications`, nên các quy tắc chống trùng,
ánh xạ người nhận và zero-content chỉ cần cài đặt một lần.

| Package | Trách nhiệm |
| --- | --- |
| `cmd/notifigrammer` | Lệnh `serve`, `migrate` |
| `internal/connector` | Interface chung, và mỗi nguồn một package con: `zentao`, `discord` |
| `internal/ingest` | Kiểm tra sự kiện, ánh xạ người nhận, chống trùng, ghi DB |
| `internal/runner` | Chạy sync, thử lại, dọn dữ liệu |
| `internal/grammar`, `internal/feed` | Chọn template và ghép câu; đọc feed và gộp nhóm |
| `internal/users` | Người dùng, ánh xạ tài khoản, token |
| `internal/api` | REST, SSE, xác thực |
| `internal/store` | pgx, migration nhúng trong binary (cùng cách làm với `tms/server`) |

Các đường dẫn trên tính từ `notifigrammer/server/`. Thư mục này có `go.mod` riêng, không import mã của `tms/server`.

## 3. Luồng xử lý

### 3.1 Webhook ZenTao

1. So sánh chuỗi bí mật trong URL theo thời gian hằng số. Sai thì trả `401`. Body bị bỏ qua hoàn toàn, không đọc và không lưu.
2. Đặt `sync_cursors.next_run_at = now()`, gọi `pg_notify` để đánh thức scheduler, trả `202`. Nếu ghi DB lỗi thì trả `503`.
3. Scheduler chạy sync ZenTao, tối đa một lượt mỗi giây.

Yêu cầu sync nằm trong DB nên không mất khi tiến trình khởi động lại. Nếu webhook không tới, lượt sync định kỳ vẫn đọc được sự kiện, kể cả bình luận.

### 3.2 Sync bù

- Mỗi nguồn có một hoặc nhiều `scope`, ví dụ mỗi kênh Discord là một scope.
- Chu kỳ mặc định là 2 phút. Mỗi lần đọc lùi lại một đoạn trước con trỏ (50 action với ZenTao), để bắt các sự kiện hiện ra muộn. Ràng buộc unique loại phần trùng.
- Con trỏ và các thông báo mới được ghi trong cùng transaction. Nếu tiến trình dừng giữa chừng, lần sau đọc lại từ con trỏ cũ.
- `pg_try_advisory_lock` giữ trên một kết nối riêng, nên khi có nhiều bản chạy, mỗi nguồn vẫn chỉ có một bản sync. Listener Discord dùng cùng cơ chế. Kết nối này phải nối thẳng tới PostgreSQL, không qua PgBouncer ở chế độ transaction, vì khóa gắn với phiên kết nối.
- Lần chạy đầu đặt con trỏ tại thời điểm hiện tại, không nạp lịch sử cũ.
- Sync lỗi thì tăng `failures` và giãn chu kỳ tới tối đa 30 phút, tách riêng từng nguồn.

### 3.3 Đẩy tới client

`Ingest` gọi `pg_notify('notifications', recipient_id)` trong transaction, và chỉ khi có dòng mới. Bản API đang giữ
kết nối SSE của người đó gửi `event: changed` kèm số chưa đọc. Client tải lại trang đầu của feed.

SSE chỉ báo có thay đổi và không mang dữ liệu thông báo. Khi mất kết nối, client nối lại rồi tải trang đầu, nên server
không cần phát lại sự kiện bị lỡ. Server gửi heartbeat mỗi 25 giây.
Reverse proxy phải tắt buffering cho đường dẫn này và bật HTTP/2, vì với HTTP/1.1 trình duyệt chỉ cho 6 kết nối SSE
trên mỗi tên miền, tính chung mọi tab [7].

### 3.4 Ví dụ: Lan giao Bug #1234 cho An

```mermaid
sequenceDiagram
  participant Z as ZenTao
  participant N as Notifigrammer
  participant DB as PostgreSQL
  participant C as Client của An
  Z->>N: webhook "có thay đổi" (URL bí mật)
  N->>DB: đặt next_run_at = now()
  N-->>Z: 202
  N->>Z: đọc nhật ký công ty
  Z-->>N: action 88123, bug 1234, giao cho an.tv
  N->>Z: đọc bug 1234 (người mở, người được giao)
  N->>DB: ghi thông báo và con trỏ, NOTIFY
  N-->>C: SSE "changed"
  C->>N: GET /api/v1/notifications
  N-->>C: "Lan đã giao Bug #1234 cho bạn trong Dự án A"
  C->>Z: An nhấp, trình duyệt mở trang bug
  Z-->>C: ZenTao tự kiểm tra quyền và hiển thị
```

## 4. Connector

```go
type Event struct {
	ExternalID string    // giống nhau ở mọi đường nạp của cùng một nguồn
	Type       string    // động từ: "assigned", "mentioned", "commented"
	Subject    Actor     // ID và tên hiển thị tại nguồn
	Object     Ref       // loại, ID, nhãn ngắn
	Context    Ref       // dự án, kênh
	Recipients []string  // ID người dùng tại nguồn
	OccurredAt time.Time
}

// Mọi nguồn đều phải có đường sync.
type Connector interface {
	Source() string
	Sync(ctx context.Context, scope string, cursor json.RawMessage) (events []Event, next json.RawMessage, err error)
}

// Nguồn báo có thay đổi qua HTTP. Trả về các scope cần sync ngay.
type SignalSource interface {
	Signal(r *http.Request) (scopes []string, err error)
}

// Nguồn giữ kết nối dài.
type StreamSource interface {
	Run(ctx context.Context, emit func(context.Context, Event) error) error
}
```

Thêm một nguồn mới gồm một package connector, các dòng template và cấu hình bí mật.

| Nguồn | Thời gian thực | Sync bù | `external_id` | Khi nhấp |
| --- | --- | --- | --- | --- |
| ZenTao | Webhook báo thay đổi, sau đó sync ngay | Đọc nhật ký hoạt động theo ID action (mục 4.2) | ID action | Mở trang ZenTao |
| Discord | Bot trên Gateway | API đọc tin nhắn theo kênh, `after` ID cuối | ID tin nhắn | Mở deep link Discord |

- Nếu một sự kiện nhắm tới cùng một người vì nhiều lý do, connector chỉ giữ lý do mạnh nhất: `assigned`, rồi `mentioned`, rồi `commented`.
- Bot Discord chỉ thấy những kênh nó được mời vào. Thiết kế không xin quyền đọc nội dung (`MESSAGE_CONTENT`). Tài liệu [6] chỉ liệt kê `content`, `embeds`, `attachments`, `components` và `poll` là bị ẩn khi thiếu quyền này, không có `mentions`. Tin nhắn nhắc chính bot hoặc gửi riêng cho bot vẫn có nội dung, nên connector chỉ chép các trường cần dùng và bỏ phần còn lại trước khi gọi `Ingest`.
- Khi mất kết nối ngắn, bot dùng Resume của Gateway để nhận lại sự kiện. Khi Resume không được, sync theo kênh bù phần còn thiếu. Bot cần quyền `VIEW_CHANNEL` và `READ_MESSAGE_HISTORY`.
- `@everyone` và `@here` bị bỏ qua trong MVP, vì mỗi tin sẽ sinh thông báo cho cả server.
- Người tự tạo sự kiện không nhận thông báo về chính mình.

### 4.1 TBChat (tạm hoãn)

TBChat không thuộc MVP. Khi làm lại, team TBChat cần cung cấp một API có cursor, trả các trường của `Event`, không kèm nội dung
tin nhắn và giữ tối thiểu 7 ngày. Webhook có chữ ký HMAC-SHA256 là phần thêm để giảm độ trễ. API là phần bắt buộc, vì webhook
đứng một mình không có cách bù sự kiện bị mất.

### 4.2 Cách đọc ZenTao ALM 21.6.beta

Kết quả dưới đây lấy từ mã nguồn đúng bản 21.6.beta [5] và từ việc chạy bản đó bằng image `easysoft/zentao:21.6.beta`, tạo bug, giao,
sửa, bình luận và xử lý rồi xem ZenTao trả về gì.

| Cách đọc | Kết quả ở 21.6.beta |
| --- | --- |
| Webhook tùy chỉnh | Gửi `objectType`, `objectID`, `product`, `action`, `actor`, `date`. Không có chữ ký, người nhận hay ID action |
| REST API `/bugs/{id}` | Có lịch sử `actions`, nhưng người thực hiện và người được giao **chỉ là tên hiển thị**, không phải tài khoản. Hai người trùng tên thì không phân biệt được |
| REST API danh sách bug theo `lastEditedDate` | Bình luận **không** làm đổi `lastEditedDate`, nên mất webhook là mất bình luận. ID sản phẩm sai thì API trả bug của sản phẩm khác, không báo lỗi |
| Nhật ký công ty `/company-dynamic-all.json` | Có ID action tăng dần, **tài khoản** người thực hiện, tài khoản người được giao, mọi loại hành động kể cả bình luận |

**Cách làm:** đọc nhật ký công ty để biết chuyện gì xảy ra, rồi gọi `/bugs/{id}` để lấy người mở và người đang được giao. Cả hai đều qua
HTTP bằng cùng một tài khoản, nên **không cần quyền vào database của ZenTao**.

- **Tài khoản đồng bộ** là một tài khoản riêng, không phải admin, có hai quyền `company-dynamic` và `bug-view`, và đọc được các sản phẩm cần theo dõi.
- **Con trỏ** là ID action lớn nhất đã đọc. Mỗi trang có ít nhất 50 action và luôn đủ ngày cuối cùng. Sau khi ngừng lâu, sync đọc lùi từng trang cho tới con trỏ.
- **Nhật ký có tiêu đề bug và bình luận.** Tài khoản đồng bộ còn thấy hoạt động của cả sản phẩm riêng tư mà nó không có quyền mở. Connector chỉ giải mã các trường cần dùng và chỉ giữ các sản phẩm được chọn khi kết nối.
- **Giao bug bằng form sửa** không sinh action `assigned`. Connector nhận ra nhờ lịch sử thay đổi của action `edited`. Lịch sử này chỉ có tên hiển thị, nên nếu trùng tên thì dùng người đang được giao lúc đọc.
- **Múi giờ:** nhật ký ghi giờ theo cấu hình ZenTao, mặc định `Asia/Shanghai`. Nhập múi giờ khác khi kết nối nếu công ty đã đổi. Đặt sai chỉ làm lệch giờ hiển thị, không làm mất thông báo.
- **Phiên hết hạn** được trả bằng chuyển hướng tới trang đăng nhập, bug không tồn tại trả mã 400. Connector xử lý cả hai.
- **Webhook:** chọn kiểu gửi đồng bộ, vì kiểu bất đồng bộ chờ cron chạy mỗi phút. Bỏ chọn `comment` và `text`. ZenTao gửi một lần, không gửi lại, và không kiểm tra chứng chỉ TLS của bên nhận. Ở kiểu đồng bộ, thao tác của người dùng phải chờ phản hồi, tối đa 30 giây, nên reverse proxy trước Notifigrammer cần timeout khoảng 2 giây.
- ZenTao ghi URL webhook vào log của nó, nên chuỗi bí mật trong URL chỉ được phép kích hoạt sync.

**Đã đo:** thông báo có mặt trong DB khoảng 1 giây sau thao tác trên ZenTao, trên một máy và gần như không tải. Bình luận và việc giao bug
diễn ra lúc Notifigrammer đang tắt vẫn được nạp khi bật lại. Chuỗi đánh dấu đặt trong tiêu đề, mô tả và bình luận không xuất hiện trong DB.

**Rủi ro còn lại:** `company-dynamic-all.json` là trang của ZenTao ở dạng JSON, không phải API được công bố, nên có thể đổi khi nâng cấp.
Cần chạy lại bài thử này trước mỗi lần nâng cấp ZenTao. Phương án dự phòng là một view MySQL chỉ đọc trên `zt_action`.

## 5. Dữ liệu

```sql
CREATE TABLE users (
    id           BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    auth_subject TEXT NOT NULL UNIQUE,
    display_name TEXT NOT NULL,
    locale       TEXT NOT NULL DEFAULT 'vi' CHECK (locale IN ('vi', 'en', 'zh')),
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- The accounts a person has in each source.
CREATE TABLE source_identities (
    source_type TEXT NOT NULL,
    external_id TEXT NOT NULL,
    user_id     BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    PRIMARY KEY (source_type, external_id)
);
CREATE INDEX source_identities_user ON source_identities (user_id);

-- Bearer tokens issued from the command line until single sign-on is chosen.
CREATE TABLE access_tokens (
    token_hash BYTEA PRIMARY KEY,
    user_id    BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at TIMESTAMPTZ NOT NULL
);

-- Zero-content: labels are short identifiers, never titles, message text or URLs.
CREATE TABLE notifications (
    id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    recipient_id  BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    source_type   TEXT NOT NULL,
    external_id   TEXT NOT NULL CHECK (char_length(external_id) <= 128),
    event_type    TEXT NOT NULL,
    subject_id    TEXT NOT NULL,
    subject_label TEXT NOT NULL CHECK (char_length(subject_label) <= 80),
    object_label  TEXT NOT NULL DEFAULT '' CHECK (char_length(object_label) <= 64),
    context_label TEXT NOT NULL DEFAULT '' CHECK (char_length(context_label) <= 80),
    target_ref    JSONB NOT NULL CHECK (octet_length(target_ref::text) <= 256),
    group_key     TEXT NOT NULL CHECK (char_length(group_key) <= 200),
    ingested_via  TEXT NOT NULL CHECK (ingested_via IN ('webhook', 'stream', 'sync')),
    occurred_at   TIMESTAMPTZ NOT NULL,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    read_at       TIMESTAMPTZ,
    UNIQUE (source_type, recipient_id, external_id)
);
CREATE INDEX notifications_feed ON notifications (recipient_id, group_key, id DESC);
CREATE INDEX notifications_retention ON notifications (created_at);

-- form is chosen by the number of distinct people in a group: 1, 2, or 3 and more.
CREATE TABLE notification_templates (
    source_type TEXT NOT NULL,
    event_type  TEXT NOT NULL,
    locale      TEXT NOT NULL CHECK (locale IN ('vi', 'en', 'zh')),
    form        TEXT NOT NULL CHECK (form IN ('one', 'two', 'many')),
    body        TEXT NOT NULL,
    PRIMARY KEY (source_type, event_type, locale, form)
);

-- nudged_at is set by a webhook: sync soon.
CREATE TABLE sync_cursors (
    source_type TEXT NOT NULL,
    scope       TEXT NOT NULL,
    cursor      JSONB NOT NULL,
    nudged_at   TIMESTAMPTZ,
    last_status TEXT NOT NULL DEFAULT 'ok' CHECK (last_status IN ('ok', 'failed')),
    last_error  TEXT NOT NULL DEFAULT '',
    failures    INT NOT NULL DEFAULT 0,
    next_run_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (source_type, scope)
);
```

- **`target_ref`** chỉ có loại, ID và ID cha, ví dụ `{"kind":"bug","id":"1234"}`. Discord cần `parent` (server và kênh) để mở đúng tin nhắn. Client tự dựng URL từ cấu hình.
- **Mỗi `source_type` là một máy chủ.** Nếu sau này có hai ZenTao, máy chủ thứ hai cần tên nguồn riêng, vì ID action của hai bên sẽ trùng nhau.
- **`last_error`** chỉ ghi mã lỗi và bước bị lỗi, không ghi payload.
- **Người nhận chưa ánh xạ** bị bỏ qua và được đếm trong metric. Quản trị viên nhập ánh xạ bằng CSV trong MVP.
- **Dọn dữ liệu** chạy mỗi giờ, xóa theo lô 5.000 dòng: thông báo quá 90 ngày. Khoảng đọc lùi của sync ngắn hơn 90 ngày nhiều, nên thông báo đã xóa không bị tạo lại.
- **Mục tiêu 500 byte** tính cả index, đo trên PostgreSQL 16 với dữ liệu giả lập: 434 byte khi chỉ có ZenTao (200.000 dòng), 505 byte khi một nửa là Discord (1 triệu dòng), tức là sát ngưỡng. Nếu dữ liệu thật vượt, băm `group_key` còn 16 byte, đo được 408 byte.

## 6. Ghép câu và gộp nhóm

`group_key` là chuỗi `nguồn:động_từ:loại_đối_tượng:id:ngày`, ví dụ
`zentao:commented:bug:1234:2026-12-22`. Phần ngày (theo múi giờ cấu hình) giữ cho một nhóm không kéo dài mãi.

Mẫu câu được chọn theo số người khác nhau trong nhóm, không theo số sự kiện:

| `form` | vi | en | zh |
| --- | --- | --- | --- |
| `one` | {subject} đã bình luận về {object} trong {context} | {subject} commented on {object} in {context} | {subject} 在 {context} 评论了 {object} |
| `two` | {subject} và {subject2} đã bình luận về {object} trong {context} | {subject} and {subject2} commented on {object} in {context} | {subject} 和 {subject2} 在 {context} 评论了 {object} |
| `many` | {subject} và {others} người khác đã bình luận về {object} trong {context} | {subject} and {others} others commented on {object} in {context} | {subject} 等 {total} 人在 {context} 评论了 {object} |

`many` bắt đầu từ ba người, nên `{others}` luôn từ 2 trở lên và tiếng Anh không cần dạng số ít. Nếu thiếu template,
server dùng mẫu chung của loại `*`. Thiếu ngôn ngữ thì dùng `en`.

Server ghép câu và trả về từng đoạn, client chỉ in đậm và hiển thị. Nhờ vậy, sửa câu hoặc thêm nguồn không cần phát hành lại app.

Truy vấn feed gộp ngay khi đọc:

```sql
SELECT group_key,
       max(id)                         AS last_id,
       count(*)                        AS events,
       count(DISTINCT subject_id)      AS actors,
       count(*) FILTER (WHERE read_at IS NULL) AS unread
FROM notifications
WHERE recipient_id = $1
GROUP BY group_key
HAVING $2::bigint IS NULL OR max(id) < $2
ORDER BY last_id DESC
LIMIT $3;
```

`last_id` là cursor. Nhóm có sự kiện mới sẽ nhảy lên đầu và không lặp lại ở trang sau. Truy vấn này quét toàn bộ
thông báo của một người trong 90 ngày. Trên 1 triệu dòng giả lập, nó mất khoảng 5 ms với người có 1.000 thông báo và
khoảng 115 ms với người có 21.000 (một lần đo, chưa có tải đồng thời). Nếu p95 vượt 200 ms, bước đầu tiên là thêm bảng tổng hợp theo nhóm, trước khi nghĩ đến read replica.

## 7. API

Mọi endpoint `/api/v1` cần phiên đăng nhập và chỉ trả dữ liệu của chính người gọi.

| Endpoint | Hành vi |
| --- | --- |
| `POST /webhooks/{source}` | MVP chỉ có `zentao`. `202` đã nhận, `401` sai chuỗi bí mật, `503` không ghi được |
| `GET /api/v1/notifications?cursor=&limit=30&unread=` | Danh sách nhóm, tối đa 100 |
| `GET /api/v1/notifications/unread-count` | Số nhóm chưa đọc |
| `POST /api/v1/notifications/{id}/read` | Đánh dấu cả nhóm chứa `id`, chỉ tới `id` đó |
| `POST /api/v1/notifications/read-all` | Nhận `up_to_id`, đánh dấu tới ID đó |
| `GET /api/v1/notifications/stream` | SSE |
| `GET /healthz`, `GET /metrics` | Chỉ mở trong mạng nội bộ |

Giới hạn "tới `id`" giữ cho thông báo vừa đến khi người dùng đang bấm vẫn ở trạng thái chưa đọc.

```json
{
  "items": [{
    "id": 90121,
    "source": "zentao",
    "event_type": "commented",
    "segments": [
      { "role": "subject", "text": "An" },
      { "role": "text", "text": " và " },
      { "role": "subject", "text": "Bình" },
      { "role": "text", "text": " đã bình luận về " },
      { "role": "object", "text": "Bug #1234" },
      { "role": "text", "text": " trong " },
      { "role": "context", "text": "Dự án A" }
    ],
    "events": 3,
    "unread": 2,
    "target_ref": { "kind": "bug", "id": "1234" },
    "occurred_at": "2026-12-22T03:57:15Z"
  }],
  "next_cursor": "90121"
}
```

**Khi nhấp thông báo:** client mở đối tượng tại nguồn bằng link và gọi `read`. Người dùng dùng phiên đăng nhập sẵn có ở ZenTao hoặc
Discord, nên Notifigrammer không giữ token của họ và nguồn tự kiểm tra quyền. Đổi lại, khi đối tượng đã bị xóa, người dùng thấy
trang lỗi của nguồn chứ không phải câu "Nội dung này đã bị xóa…" như RFC mô tả. Câu đó cần tải dữ liệu ngay trong app, để dành cho TBChat.

## 8. Bảo mật

- **Bí mật của connector:** người quản trị nhập trong app. Server mã hoá bằng AES-256-GCM rồi lưu trong DB. Khoá nằm ở tệp riêng ngoài DB (`NOTIFI_KEY_FILE`), và API không trả bí mật về.
- **Quyền của tài khoản đồng bộ:** tài khoản ZenTao và bot Discord chỉ có quyền đọc.
- **Rò rỉ qua nhãn:** tên dự án và tên kênh vẫn hiển thị với người đã nhận thông báo, kể cả khi sau đó họ mất quyền. RFC không đồng bộ ACL nên rủi ro này được chấp nhận. Có thể cấu hình để ẩn `context_label` theo dự án.
- **Repo công khai:** `notifigrammer/` nằm trong repo Daypick đang công khai. Địa chỉ máy chủ, tên dự án, ID kênh và bảng ánh xạ người dùng chỉ nằm trong cấu hình lúc chạy, không đưa vào mã, dữ liệu mẫu hay test.
- **Log:** không ghi body, chữ ký hay URL webhook đầy đủ.
- **SSE trên web:** dùng cookie `HttpOnly`, `SameSite=Lax`, vì `EventSource` không gửi được header tùy chọn.

## 9. Vận hành

| SLO | Cách đo | Cảnh báo |
| --- | --- | --- |
| Mất dưới 0,1% | Đối soát hằng ngày: đếm sự kiện ở nguồn và số đã nạp trong cùng khung giờ | Vượt 0,1% |
| p95 không quá 3 giây | `created_at - occurred_at`, gồm cả ZenTao và Discord | Vượt 3 giây trong 10 phút |
| Tối đa 500 byte/bản ghi | Kích thước bảng và index chia số dòng | Vượt 500 |

- Với Discord, tỷ lệ dòng có `ingested_via = 'sync'` cho biết đường thời gian thực bị rớt bao nhiêu. ZenTao luôn nạp bằng sync, nên đo riêng thời gian từ lúc nhận webhook.
- Cảnh báo thêm khi một nguồn sync lỗi 5 lần liền, và khi bot Discord mất kết nối quá 5 phút.
- Rollback: tắt feature flag hiển thị tab. Server vẫn nạp dữ liệu, nên bật lại không bị hổng.

| Sự cố | Kết quả |
| --- | --- |
| Notifigrammer khởi động lại | Yêu cầu sync còn trong DB, sync bù phần Discord bị lỡ |
| PostgreSQL ngừng | Webhook trả `503`, sync bù sau khi DB trở lại |
| Một nguồn ngừng | Chỉ nguồn đó trễ |
| Mất NOTIFY hoặc SSE | Client tải lại khi nối lại, dữ liệu không mất |

**Triển khai:** một image Docker chạy hai bản sau reverse proxy, dùng chung một PostgreSQL. Bản nào giữ khóa thì chạy sync
và bot Discord, bản còn lại tiếp quản khi bản kia dừng. Backup theo chính sách PostgreSQL hiện có của DevOps, nhưng thời hạn
giữ backup cũng phải tính vào thời hạn lưu dữ liệu.

**Ngưỡng rollback** theo RFC: lỗi 5xx trên 1% trong 15 phút liên tục, hoặc có bất kỳ nhãn nhạy cảm nào bị lộ. Cờ hiển thị
bật theo từng người, nên nhóm thử nghiệm 10–15 người dùng cùng một cơ chế với bản chính thức.

**Khi nào nâng cấp kiến trúc:**

| Dấu hiệu | Việc cần làm |
| --- | --- |
| Feed p95 trên 200 ms | Bảng tổng hợp theo nhóm, sau đó mới đến read replica |
| `notifications` vượt 50 triệu dòng | Phân mảnh HASH theo `recipient_id` |
| Trên 500 sự kiện/giây kéo dài, hoặc CPU/IOPS của DB trên 70% do tranh chấp khóa | Đặt NATS trước `Ingest`. `Ingest` giữ nguyên |

## 10. Kiểm thử

Chạy với PostgreSQL thật, theo cách `tms/server` đang làm.

1. Cùng một tin nhắn Discord đến qua Gateway và sync đồng thời chỉ tạo một dòng.
2. Dừng sync giữa transaction rồi chạy lại: không mất và không trùng.
3. Webhook sai chuỗi bí mật trả `401`. 100 webhook trong một giây chỉ gây tối đa vài lượt sync.
4. Đặt một chuỗi đánh dấu vào nội dung nguồn, sau khi xử lý tìm trong mọi bảng và log: không được thấy.
5. Gộp 1, 2, 3 và 10 người ở cả ba ngôn ngữ; một người bình luận 5 lần vẫn dùng mẫu `one`.
6. Thông báo mới đến giữa lúc đọc trang 1 và trang 2 không gây lặp.
7. Người dùng A không đọc hay đánh dấu được thông báo của B.
8. Tải 500 sự kiện/giây trong 10 phút, và feed của một người có 20.000 thông báo dưới 200 ms.

## 11. Kế hoạch

| Tuần | Kết quả |
| --- | --- |
| 1 | Thử ZenTao và Discord thật (mục 12), schema, `Ingest`, webhook và sync ZenTao |
| 2 | Discord, feed gộp nhóm, template ba ngôn ngữ, đăng nhập, giao diện web tối giản, chạy shadow với 10–15 người |
| 3 | SSE, hoàn thiện giao diện web, chỉnh câu theo góp ý của nhóm thử nghiệm |
| 4 | Đối soát, cảnh báo, kiểm thử tải, mở rộng dần |

Tiến độ này theo khung 3–4 tuần của RFC, đã bỏ phần TBChat. Phần phụ thuộc bên ngoài còn lại là tài khoản đồng bộ ZenTao và bot Discord.

## 12. Cần chốt

| Câu hỏi | Đề xuất | Hạn trong RFC |
| --- | --- | --- |
| TBChat dùng webhook hay polling? | **Đã chốt:** tạm bỏ qua TBChat | 24/12 |
| Trạng thái đã đọc có đồng bộ ngược không? | Không, chỉ lưu tại Notifigrammer | 24/12 |
| Client nào trước? | Web, vì cập nhật nhanh trong giai đoạn thử nghiệm | 26/12 |
| Giữ dữ liệu bao lâu? | 90 ngày, có thể cấu hình; xem lại sau khi đo lượng thật | 28/12 |
| Đăng nhập bằng gì? | Chưa có trong RFC. Đề xuất dùng SSO công ty (OIDC). Nếu không có SSO, dùng tài khoản email và mật khẩu như `tms/server` | Trước tuần 2 |
| Mã nguồn đặt ở đâu? | **Đã chốt:** thư mục `notifigrammer/` trong repo Daypick | Trước tuần 1 |
| Có cần đọc DB của ZenTao không? | **Không cần nữa:** 21.6.beta cho đọc nhật ký qua HTTP (mục 4.2) | |

Hai việc còn phải thử trên hệ thống của công ty:

- **ZenTao:** tạo tài khoản đồng bộ với hai quyền ở mục 4.2 và chạy thử. Bản của công ty có thể có plugin hoặc tùy biến mà bản gốc không có.
- **Discord:** tạo một bot không có `MESSAGE_CONTENT` và xác nhận sự kiện vẫn có đủ danh sách người được nhắc.

## Nguồn

1. [Discord: Gateway](https://docs.discord.com/developers/events/gateway)
2. [Discord: Webhook Events](https://docs.discord.com/developers/events/webhook-events)
3. [ZenTao 15: hướng dẫn webhook](https://zentao.pm/book/ZenTaoVersion15Manual/678.html)
4. [PostgreSQL 16: Table Partitioning](https://www.postgresql.org/docs/16/ddl-partitioning.html)
5. ZenTao 21.6.beta: [webhook/model.php](https://github.com/easysoft/zentaopms/blob/zentaopms_21.6.beta_20250321/module/webhook/model.php), [webhook/control.php](https://github.com/easysoft/zentaopms/blob/zentaopms_21.6.beta_20250321/module/webhook/control.php), [action/model.php](https://github.com/easysoft/zentaopms/blob/zentaopms_21.6.beta_20250321/module/action/model.php), [company/control.php](https://github.com/easysoft/zentaopms/blob/zentaopms_21.6.beta_20250321/module/company/control.php), [api/v1/entries/bug.php](https://github.com/easysoft/zentaopms/blob/zentaopms_21.6.beta_20250321/api/v1/entries/bug.php)
6. [Discord: Message](https://docs.discord.com/developers/resources/message)
7. [MDN: Using server-sent events](https://developer.mozilla.org/en-US/docs/Web/API/Server-sent_events/Using_server-sent_events)
