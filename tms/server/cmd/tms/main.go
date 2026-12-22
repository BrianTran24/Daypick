// Command tms runs the translation management server and its maintenance tasks.
//
//	tms serve                      start the web interface (DATABASE_URL, TMS_ADDR)
//	tms migrate                    create or update the database schema
//	tms create-user -email … -password … -role translator -locales vi,zh_Hans
//	tms import -dir ../catalog     create the project and import catalog/app_*.arb
//	tms export -release 1.0.0 -out ./l10n
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/tms/internal/service"
	"github.com/daypick/tms/internal/store"
	"github.com/daypick/tms/internal/tms"
	"github.com/daypick/tms/internal/web"
)

const usage = `Cách dùng: tms <lệnh> [tuỳ chọn]

Lệnh:
  serve         chạy giao diện web (biến môi trường DATABASE_URL, TMS_ADDR, TMS_ADMIN_EMAIL, TMS_ADMIN_PASSWORD)
  migrate       tạo hoặc cập nhật cấu trúc cơ sở dữ liệu
  create-user   thêm người dùng
  import        tạo dự án và nhập các tệp app_*.arb của catalog
  export        ghi các tệp ARB của một bản đã phân phối ra thư mục

Dùng "tms <lệnh> -h" để xem tuỳ chọn của từng lệnh.
`

func main() {
	log.SetFlags(log.LstdFlags | log.Lmsgprefix)
	log.SetPrefix("tms: ")
	if len(os.Args) < 2 {
		fmt.Fprint(os.Stderr, usage)
		os.Exit(2)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	cmd, args := os.Args[1], os.Args[2:]
	var err error
	switch cmd {
	case "serve":
		err = serve(ctx, args)
	case "migrate":
		err = migrate(ctx, args)
	case "create-user":
		err = createUser(ctx, args)
	case "import":
		err = importCatalog(ctx, args)
	case "export":
		err = export(ctx, args)
	case "help", "-h", "--help":
		fmt.Print(usage)
		return
	default:
		fmt.Fprintf(os.Stderr, "Lệnh không rõ: %s\n\n%s", cmd, usage)
		os.Exit(2)
	}
	if err != nil {
		log.Fatal(err)
	}
}

func env(name, def string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return def
}

// open connects and migrates.
func open(ctx context.Context) (*pgxpool.Pool, *service.Service, error) {
	url := os.Getenv("DATABASE_URL")
	if url == "" {
		return nil, nil, errors.New("hãy đặt DATABASE_URL, ví dụ postgres://tms:tms@localhost:5432/tms?sslmode=disable")
	}
	pool, err := store.Open(ctx, url, "")
	if err != nil {
		return nil, nil, err
	}
	applied, err := store.Migrate(ctx, pool)
	if err != nil {
		pool.Close()
		return nil, nil, err
	}
	for _, name := range applied {
		log.Printf("đã áp dụng migration %s", name)
	}
	return pool, service.New(pool), nil
}

func serve(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("serve", flag.ExitOnError)
	addr := fs.String("addr", env("TMS_ADDR", ":8080"), "địa chỉ lắng nghe")
	secure := fs.Bool("secure-cookies", os.Getenv("TMS_SECURE_COOKIES") == "1", "đặt cờ Secure cho cookie (khi chạy sau HTTPS)")
	fs.Parse(args)

	pool, svc, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()

	if email, pw := os.Getenv("TMS_ADMIN_EMAIL"), os.Getenv("TMS_ADMIN_PASSWORD"); email != "" && pw != "" {
		created, err := svc.EnsureAdmin(ctx, email, pw)
		if err != nil {
			return fmt.Errorf("tạo quản trị viên đầu tiên: %w", err)
		}
		if created {
			log.Printf("đã tạo quản trị viên %s", email)
		}
	} else if has, err := svc.HasUsers(ctx); err == nil && !has {
		log.Print("chưa có người dùng nào: đặt TMS_ADMIN_EMAIL và TMS_ADMIN_PASSWORD, hoặc chạy tms create-user -role admin")
	}

	handler, err := web.New(svc, *secure)
	if err != nil {
		return err
	}
	srv := &http.Server{Addr: *addr, Handler: handler, ReadHeaderTimeout: 10 * time.Second}
	errc := make(chan error, 1)
	go func() { errc <- srv.ListenAndServe() }()
	log.Printf("đang chạy tại http://localhost%s", displayAddr(*addr))
	select {
	case err := <-errc:
		return err
	case <-ctx.Done():
		log.Print("đang dừng…")
		shutdown, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		return srv.Shutdown(shutdown)
	}
}

func displayAddr(addr string) string {
	if strings.HasPrefix(addr, ":") {
		return addr
	}
	if i := strings.LastIndex(addr, ":"); i >= 0 {
		return addr[i:]
	}
	return addr
}

func migrate(ctx context.Context, args []string) error {
	pool, _, err := open(ctx)
	if err != nil {
		return err
	}
	pool.Close()
	log.Print("cơ sở dữ liệu đã cập nhật")
	return nil
}

func createUser(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("create-user", flag.ExitOnError)
	email := fs.String("email", "", "email đăng nhập")
	name := fs.String("name", "", "tên hiển thị")
	password := fs.String("password", "", "mật khẩu (ít nhất 8 ký tự)")
	role := fs.String("role", "translator", "translator, operator hoặc admin")
	locales := fs.String("locales", "", "ngôn ngữ được dịch, cách nhau bởi dấu phẩy (vd. vi,zh_Hans)")
	fs.Parse(args)
	pool, svc, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()
	var list []string
	for _, l := range strings.Split(*locales, ",") {
		if l = strings.TrimSpace(l); l != "" {
			list = append(list, l)
		}
	}
	id, err := svc.CreateUserCLI(ctx, *email, *name, *password, tms.Role(*role), list)
	if err != nil {
		return err
	}
	log.Printf("đã tạo người dùng #%d %s (%s)", id, *email, *role)
	return nil
}

// catalogConfig is the part of ../tms.json the import reads: language names.
type catalogConfig struct {
	SourceLocale string `json:"sourceLocale"`
	Locales      map[string]struct {
		Name string `json:"name"`
	} `json:"locales"`
}

func importCatalog(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("import", flag.ExitOnError)
	dir := fs.String("dir", filepath.Join("..", "catalog"), "thư mục chứa app_<locale>.arb")
	config := fs.String("config", filepath.Join("..", "tms.json"), "tệp tms.json (tên ngôn ngữ); bỏ qua nếu không có")
	slug := fs.String("project", "daypick", "mã dự án")
	name := fs.String("name", "Daypick", "tên dự án")
	source := fs.String("source", "en", "ngôn ngữ nguồn (tệp mẫu app_<source>.arb)")
	approve := fs.Bool("approve", true, "đánh dấu bản dịch nhập vào là đã duyệt")
	pending := fs.String("pending", "vi", "các ngôn ngữ luôn nhập ở trạng thái chờ duyệt, cách nhau bởi dấu phẩy")
	archive := fs.Bool("archive-missing", false, "ngừng dùng các khoá không còn trong tệp nguồn")
	fs.Parse(args)

	names := map[string]string{"en": "English", "vi": "Tiếng Việt", "zh_Hans": "简体中文", "zh_Hant": "繁體中文"}
	if data, err := os.ReadFile(*config); err == nil {
		var cfg catalogConfig
		if err := json.Unmarshal(data, &cfg); err != nil {
			return fmt.Errorf("%s: %w", *config, err)
		}
		for code, l := range cfg.Locales {
			if l.Name != "" {
				names[code] = l.Name
			}
		}
	}
	nameOf := func(code string) string {
		if n := names[code]; n != "" {
			return n
		}
		return code
	}

	files, err := filepath.Glob(filepath.Join(*dir, "app_*.arb"))
	if err != nil {
		return err
	}
	type arbFile struct {
		locale  string
		entries []tms.ArbEntry
	}
	var sourceFile *arbFile
	var others []arbFile
	for _, path := range files {
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		locale, entries, err := tms.ParseARB(data)
		if err != nil {
			return fmt.Errorf("%s: %w", path, err)
		}
		if locale == "" {
			locale = strings.TrimSuffix(strings.TrimPrefix(filepath.Base(path), "app_"), ".arb")
		}
		if locale == *source {
			sourceFile = &arbFile{locale, entries}
		} else {
			others = append(others, arbFile{locale, entries})
		}
	}
	if sourceFile == nil {
		return fmt.Errorf("không thấy %s", filepath.Join(*dir, "app_"+*source+".arb"))
	}
	sort.Slice(others, func(i, j int) bool { return others[i].locale < others[j].locale })

	pool, svc, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()
	p, err := svc.EnsureProject(ctx, *slug, *name, *source, nameOf(*source))
	if err != nil {
		return err
	}
	res, err := svc.ImportSource(ctx, nil, p, sourceFile.entries, *archive)
	if err != nil {
		return err
	}
	report(res)
	pendingSet := map[string]bool{}
	for _, l := range strings.Split(*pending, ",") {
		pendingSet[strings.TrimSpace(l)] = true
	}
	existing, err := svc.Locales(ctx, p)
	if err != nil {
		return err
	}
	known := map[string]bool{}
	for _, l := range existing {
		known[l.Code] = true
	}
	for _, f := range others {
		if !known[f.locale] {
			if err := svc.SetLocaleCLI(ctx, p, f.locale, nameOf(f.locale), true); err != nil {
				return err
			}
		}
		res, err := svc.ImportTranslations(ctx, nil, p, f.locale, f.entries, *approve && !pendingSet[f.locale])
		if err != nil {
			return fmt.Errorf("%s: %w", f.locale, err)
		}
		report(res)
	}
	return nil
}

func report(r service.ImportResult) {
	if r.Source {
		log.Printf("%s (nguồn): %d mới, %d đổi, %d giữ nguyên, %d ngừng dùng, %d bỏ qua", r.Locale, r.Created, r.Updated, r.Unchanged, r.Archived, r.Skipped)
	} else {
		log.Printf("%s: %d phiên bản mới, %d giữ nguyên, %d bỏ qua", r.Locale, r.Saved, r.Unchanged, r.Skipped)
	}
	for _, p := range r.Problems {
		log.Printf("  bỏ qua %s", p)
	}
}

func export(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("export", flag.ExitOnError)
	slug := fs.String("project", "daypick", "mã dự án")
	release := fs.String("release", "", "phiên bản app đã phân phối")
	out := fs.String("out", "l10n", "thư mục ghi tệp ARB")
	fs.Parse(args)
	if *release == "" {
		return errors.New("hãy chọn -release")
	}
	pool, svc, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()
	p, err := svc.Project(ctx, *slug)
	if err != nil {
		return fmt.Errorf("dự án %s: %w", *slug, err)
	}
	rel, err := svc.Release(ctx, p, *release)
	if err != nil {
		return fmt.Errorf("bản phát hành %s: %w", *release, err)
	}
	files, err := svc.ExportFiles(ctx, p, rel)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(*out, 0o755); err != nil {
		return err
	}
	for _, f := range files {
		if err := os.WriteFile(filepath.Join(*out, f.Name), f.Data, 0o644); err != nil {
			return err
		}
		log.Printf("đã ghi %s", filepath.Join(*out, f.Name))
	}
	return nil
}
