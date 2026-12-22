// Command tms runs the translation management server and its maintenance tasks.
//
//	tms serve                      start the web interface (DATABASE_URL, TMS_ADDR)
//	tms migrate                    create or update the database schema
//	tms create-user -email … -password … -role translator -locales vi,zh_Hans
//	tms import                     create the project, import the app's English and catalog/app_*.arb
//	tms import -source-only        send only the app's English texts
//	tms approve -locale vi         approve everything that waits for review
//	tms downloadable -locale vi    let the app download a language
//	tms publish -notes "…"         publish the next release
//	tms keygen                     create the key that signs what the app downloads
//	tms export -release 3 -out ./l10n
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
  serve         chạy giao diện web (biến môi trường DATABASE_URL, TMS_ADDR, TMS_ADMIN_EMAIL, TMS_ADMIN_PASSWORD, TMS_SIGNING_KEY_FILE, TMS_BUILD_TOKEN)
  migrate       tạo hoặc cập nhật cấu trúc cơ sở dữ liệu
  create-user   thêm người dùng
  import        tạo dự án và nhập các tệp app_*.arb của catalog
  approve       duyệt mọi bản dịch đang chờ của một ngôn ngữ
  downloadable  cho phép (hoặc ngừng cho) app tải một ngôn ngữ
  publish       phát hành bản kế tiếp để app tự tải
  keygen        tạo khoá ký các gói app tải về
  export        ghi các tệp ARB của một bản phát hành ra thư mục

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
	case "approve":
		err = approve(ctx, args)
	case "downloadable":
		err = downloadable(ctx, args)
	case "publish":
		err = publish(ctx, args)
	case "keygen":
		err = keygen(args)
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

	opts := web.Options{SecureCookies: *secure, BuildToken: os.Getenv("TMS_BUILD_TOKEN")}
	if opts.SigningKey, err = service.LoadSigningKey(signingKeyFile()); errors.Is(err, os.ErrNotExist) {
		log.Printf("chưa có khoá ký %s nên app chưa tải được ngôn ngữ: chạy tms keygen rồi khởi động lại", signingKeyFile())
	} else if err != nil {
		return err
	} else {
		log.Printf("khoá công khai cho app: %s", service.PublicKey(opts.SigningKey))
	}
	handler, err := web.New(svc, opts)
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

// signingKeyFile is outside the repository by default.
func signingKeyFile() string {
	if f := os.Getenv("TMS_SIGNING_KEY_FILE"); f != "" {
		return f
	}
	home, err := os.UserHomeDir()
	if err != nil {
		home = "."
	}
	return filepath.Join(home, ".daypick-tms", "signing.key")
}

func keygen(args []string) error {
	fs := flag.NewFlagSet("keygen", flag.ExitOnError)
	out := fs.String("out", signingKeyFile(), "tệp khoá riêng (không đưa vào git)")
	fs.Parse(args)
	key, err := service.CreateSigningKey(*out)
	if errors.Is(err, os.ErrExist) {
		return fmt.Errorf("%s đã có; đổi khoá sẽ làm app đã cài không nhận bản dịch mới", *out)
	}
	if err != nil {
		return err
	}
	log.Printf("đã ghi khoá riêng vào %s. Hãy sao lưu và giữ kín.", *out)
	fmt.Println(service.PublicKey(key))
	return nil
}

// withProject runs f with the project of the -project flag.
func withProject(ctx context.Context, slug string, f func(*service.Service, tms.Project) error) error {
	pool, svc, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()
	p, err := svc.Project(ctx, slug)
	if err != nil {
		return fmt.Errorf("dự án %s: %w", slug, err)
	}
	return f(svc, p)
}

func approve(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("approve", flag.ExitOnError)
	slug := fs.String("project", "daypick", "mã dự án")
	locale := fs.String("locale", "", "ngôn ngữ, vd. vi")
	fs.Parse(args)
	return withProject(ctx, *slug, func(svc *service.Service, p tms.Project) error {
		n, left, err := svc.ApprovePending(ctx, nil, p, *locale)
		if err == nil {
			log.Printf("%s: đã duyệt %d bản dịch, %d bản vi phạm ràng buộc được giữ lại", *locale, n, left)
		}
		return err
	})
}

func downloadable(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("downloadable", flag.ExitOnError)
	slug := fs.String("project", "daypick", "mã dự án")
	locale := fs.String("locale", "", "ngôn ngữ, vd. vi")
	off := fs.Bool("off", false, "ngừng cho tải")
	fs.Parse(args)
	return withProject(ctx, *slug, func(svc *service.Service, p tms.Project) error {
		targets, err := svc.TargetLocales(ctx, p)
		if err != nil {
			return err
		}
		for _, l := range targets {
			if l.Code == *locale {
				return svc.SetDownloadable(ctx, nil, p, *locale, !*off)
			}
		}
		return fmt.Errorf("không có ngôn ngữ dịch %q", *locale)
	})
}

func publish(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("publish", flag.ExitOnError)
	slug := fs.String("project", "daypick", "mã dự án")
	notes := fs.String("notes", "", "ghi chú")
	fs.Parse(args)
	return withProject(ctx, *slug, func(svc *service.Service, p tms.Project) error {
		rel, err := svc.Publish(ctx, nil, p, *notes)
		if err == nil {
			log.Printf("đã phát hành bản #%d", rel.Number)
		}
		return err
	})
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
	dir := fs.String("dir", filepath.Join("..", "catalog"), "thư mục chứa bản dịch app_<locale>.arb")
	sourcePath := fs.String("source-file", filepath.Join("..", "..", "flutter_clean", "lib", "l10n", "app_en.arb"), "tệp ARB bản gốc của app")
	sourceOnly := fs.Bool("source-only", false, "chỉ gửi bản gốc, không đụng đến bản dịch trên TMS")
	config := fs.String("config", filepath.Join("..", "tms.json"), "tệp tms.json (tên ngôn ngữ); bỏ qua nếu không có")
	slug := fs.String("project", "daypick", "mã dự án")
	name := fs.String("name", "Daypick", "tên dự án")
	source := fs.String("source", "en", "ngôn ngữ nguồn")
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

	files := []string{*sourcePath}
	if !*sourceOnly {
		more, err := filepath.Glob(filepath.Join(*dir, "app_*.arb"))
		if err != nil {
			return err
		}
		files = append(files, more...)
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
		if path == *sourcePath {
			if locale != *source {
				return fmt.Errorf("%s là tệp %s, không phải bản gốc %s", path, locale, *source)
			}
			sourceFile = &arbFile{locale, entries}
		} else if locale != *source {
			others = append(others, arbFile{locale, entries})
		}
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
	release := fs.Int("release", 0, "số bản phát hành (mặc định: bản mới nhất)")
	out := fs.String("out", "l10n", "thư mục ghi tệp ARB")
	fs.Parse(args)
	pool, svc, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()
	p, err := svc.Project(ctx, *slug)
	if err != nil {
		return fmt.Errorf("dự án %s: %w", *slug, err)
	}
	var rel tms.Release
	if *release == 0 {
		rel, err = svc.LatestRelease(ctx, p)
	} else {
		rel, err = svc.Release(ctx, p, *release)
	}
	if err != nil {
		return fmt.Errorf("bản phát hành: %w", err)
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
