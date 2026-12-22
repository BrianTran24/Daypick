// Command notifigrammer collects notifications from several sources into one feed.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"sync"
	"syscall"
	"time"
	_ "time/tzdata"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/notifigrammer/internal/api"
	"github.com/daypick/notifigrammer/internal/feed"
	"github.com/daypick/notifigrammer/internal/grammar"
	"github.com/daypick/notifigrammer/internal/ingest"
	"github.com/daypick/notifigrammer/internal/runner"
	"github.com/daypick/notifigrammer/internal/secret"
	"github.com/daypick/notifigrammer/internal/sources"
	"github.com/daypick/notifigrammer/internal/store"
	"github.com/daypick/notifigrammer/internal/users"
)

const usage = `Cách dùng: notifigrammer <lệnh> [tuỳ chọn]

Lệnh:
  serve          chạy API và các connector đã kết nối trong app
  migrate        tạo hoặc cập nhật cấu trúc cơ sở dữ liệu
  add-user       thêm hoặc sửa một người dùng, có thể kèm quyền quản trị
  import-users   nhập người dùng và tài khoản của họ ở từng nguồn từ tệp CSV
  token          cấp token truy cập cho một người dùng
  revoke         thu hồi mọi token của một người dùng
  status         xem tình trạng sync của từng nguồn

Dùng "notifigrammer <lệnh> -h" để xem tuỳ chọn. Biến môi trường được liệt kê trong README.md.
`

func main() {
	log.SetFlags(log.LstdFlags | log.Lmsgprefix)
	log.SetPrefix("notifigrammer: ")
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	commands := map[string]func(context.Context, []string) error{
		"serve": serve, "migrate": migrate, "import-users": importUsers,
		"add-user": addUser, "token": token, "revoke": revoke, "status": status,
	}
	if len(os.Args) < 2 || commands[os.Args[1]] == nil {
		fmt.Fprint(os.Stderr, usage)
		os.Exit(2)
	}
	if err := commands[os.Args[1]](ctx, os.Args[2:]); err != nil {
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
func open(ctx context.Context) (*pgxpool.Pool, error) {
	url := os.Getenv("DATABASE_URL")
	if url == "" {
		return nil, errors.New("hãy đặt DATABASE_URL (xem README.md)")
	}
	pool, err := store.Open(ctx, url, "")
	if err != nil {
		return nil, err
	}
	applied, err := store.Migrate(ctx, pool)
	if err != nil {
		pool.Close()
		return nil, err
	}
	for _, name := range applied {
		log.Printf("đã áp dụng migration %s", name)
	}
	return pool, nil
}

func serve(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("serve", flag.ExitOnError)
	addr := fs.String("addr", env("NOTIFI_ADDR", ":8090"), "địa chỉ lắng nghe")
	interval := fs.Duration("sync-interval", 2*time.Minute, "khoảng cách giữa hai lần sync của một phạm vi")
	keep := fs.Int("retention-days", 90, "số ngày giữ thông báo")
	fs.Parse(args)
	if *interval < time.Second || *keep < 1 {
		return errors.New("sync-interval tối thiểu 1s, retention-days tối thiểu 1")
	}
	loc, err := time.LoadLocation(env("NOTIFI_TIMEZONE", "Asia/Ho_Chi_Minh"))
	if err != nil {
		return err
	}
	hook := os.Getenv("ZENTAO_WEBHOOK_SECRET")
	if hook != "" && len(hook) < 24 {
		return errors.New("ZENTAO_WEBHOOK_SECRET cần ít nhất 24 ký tự")
	}
	keyFile := os.Getenv("NOTIFI_KEY_FILE")
	if keyFile == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return errors.New("hãy đặt NOTIFI_KEY_FILE (xem README.md)")
		}
		keyFile = filepath.Join(home, ".notifigrammer", "secret.key")
	}
	box, err := secret.Open(keyFile)
	if err != nil {
		return err
	}
	pool, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()
	templates, err := grammar.Load(ctx, pool)
	if err != nil {
		return err
	}

	ctx, cancel := context.WithCancel(ctx)
	run := runner.New(pool, ingest.New(loc), *interval)
	hub := api.NewHub()
	conns := sources.New(pool, box, run, os.Getenv("DISCORD_API"))
	var wg sync.WaitGroup
	defer wg.Wait()
	defer cancel()
	wg.Go(func() { hub.Listen(ctx, pool) })
	wg.Go(func() { run.Clean(ctx, time.Duration(*keep)*24*time.Hour) })
	wg.Go(func() { conns.Run(ctx) })

	srv := &http.Server{Addr: *addr, ReadHeaderTimeout: 10 * time.Second, Handler: (&api.Server{
		Pool: pool, Feed: feed.New(pool, templates), Users: users.New(pool), Runner: run, Hub: hub,
		Sources: conns, ZentaoSecret: hook, Done: ctx.Done(),
	}).Handler()}
	errc := make(chan error, 1)
	go func() { errc <- srv.ListenAndServe() }()
	log.Printf("đang lắng nghe tại %s", *addr)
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

func migrate(ctx context.Context, _ []string) error {
	pool, err := open(ctx)
	if err != nil {
		return err
	}
	pool.Close()
	log.Print("cơ sở dữ liệu đã cập nhật")
	return nil
}

func importUsers(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("import-users", flag.ExitOnError)
	path := fs.String("file", "users.csv", "tệp CSV: login,name,locale rồi mỗi nguồn một cột (zentao,discord)")
	fs.Parse(args)
	f, err := os.Open(*path)
	if err != nil {
		return err
	}
	defer f.Close()
	pool, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()
	n, err := users.New(pool).Import(ctx, f)
	if err != nil {
		return err
	}
	log.Printf("đã nhập %d người dùng", n)
	return nil
}

func addUser(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("add-user", flag.ExitOnError)
	login := fs.String("login", "", "login của người dùng")
	name := fs.String("name", "", "tên hiển thị")
	locale := fs.String("locale", "vi", "vi, en hoặc zh")
	admin := fs.Bool("admin", false, "cho phép kết nối nguồn trong app")
	fs.Parse(args)
	pool, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()
	if err := users.New(pool).Add(ctx, *login, *name, *locale, *admin); err != nil {
		return err
	}
	log.Printf("đã lưu %s", *login)
	return nil
}

func token(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("token", flag.ExitOnError)
	login := fs.String("login", "", "login của người dùng")
	days := fs.Int("days", 30, "số ngày có hiệu lực")
	fs.Parse(args)
	pool, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()
	t, err := users.New(pool).IssueToken(ctx, *login, time.Duration(*days)*24*time.Hour)
	if err != nil {
		return err
	}
	fmt.Println(t)
	return nil
}

func revoke(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("revoke", flag.ExitOnError)
	login := fs.String("login", "", "login của người dùng")
	fs.Parse(args)
	pool, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()
	n, err := users.New(pool).RevokeTokens(ctx, *login)
	if err != nil {
		return err
	}
	log.Printf("đã thu hồi %d token", n)
	return nil
}

func status(ctx context.Context, _ []string) error {
	pool, err := open(ctx)
	if err != nil {
		return err
	}
	defer pool.Close()
	all, err := runner.New(pool, nil, 0).Status(ctx)
	if err != nil {
		return err
	}
	for _, s := range all {
		fmt.Printf("%s/%s  %s  lỗi liên tiếp: %d  lần tới: %s  %s\n", s.Source, s.Scope, s.Last, s.Failures, s.Next.Local().Format(time.DateTime), s.Error)
	}
	return nil
}
