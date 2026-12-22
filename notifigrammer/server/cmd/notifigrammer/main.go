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
	"strings"
	"sync"
	"syscall"
	"time"
	_ "time/tzdata"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/daypick/notifigrammer/internal/api"
	"github.com/daypick/notifigrammer/internal/connector"
	"github.com/daypick/notifigrammer/internal/connector/discord"
	"github.com/daypick/notifigrammer/internal/connector/zentao"
	"github.com/daypick/notifigrammer/internal/feed"
	"github.com/daypick/notifigrammer/internal/grammar"
	"github.com/daypick/notifigrammer/internal/ingest"
	"github.com/daypick/notifigrammer/internal/runner"
	"github.com/daypick/notifigrammer/internal/store"
	"github.com/daypick/notifigrammer/internal/users"
)

const usage = `Cách dùng: notifigrammer <lệnh> [tuỳ chọn]

Lệnh:
  serve          chạy API và các connector đã cấu hình
  migrate        tạo hoặc cập nhật cấu trúc cơ sở dữ liệu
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
		"token": token, "revoke": revoke, "status": status,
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

func list(name string) []string {
	return strings.FieldsFunc(os.Getenv(name), func(r rune) bool { return r == ',' || r == ' ' })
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

// connectors builds the sources whose settings are present. A half-configured source is an error.
func connectors() ([]connector.Connector, error) {
	var out []connector.Connector
	if base := os.Getenv("ZENTAO_URL"); base != "" {
		login, password, products := os.Getenv("ZENTAO_ACCOUNT"), os.Getenv("ZENTAO_PASSWORD"), list("ZENTAO_PRODUCTS")
		if login == "" || password == "" || len(products) == 0 {
			return nil, errors.New("ZenTao cần ZENTAO_ACCOUNT, ZENTAO_PASSWORD và ZENTAO_PRODUCTS")
		}
		if s := os.Getenv("ZENTAO_WEBHOOK_SECRET"); s != "" && len(s) < 24 {
			return nil, errors.New("ZENTAO_WEBHOOK_SECRET cần ít nhất 24 ký tự")
		}
		// ZenTao's own default, unless its config/my.php says otherwise.
		zone, err := time.LoadLocation(env("ZENTAO_TIMEZONE", "Asia/Shanghai"))
		if err != nil {
			return nil, err
		}
		out = append(out, zentao.New(base, login, password, products, zone))
	}
	if token := os.Getenv("DISCORD_BOT_TOKEN"); token != "" {
		channels := list("DISCORD_CHANNELS")
		if len(channels) == 0 {
			return nil, errors.New("Discord cần DISCORD_CHANNELS")
		}
		out = append(out, discord.New(token, channels))
	}
	return out, nil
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
	sources, err := connectors()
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
	var wg sync.WaitGroup
	defer wg.Wait()
	defer cancel()
	wg.Go(func() { hub.Listen(ctx, pool) })
	wg.Go(func() { run.Clean(ctx, time.Duration(*keep)*24*time.Hour) })
	for _, c := range sources {
		log.Printf("nguồn %s: %d phạm vi", c.Source(), len(c.Scopes()))
		wg.Go(func() { run.Run(ctx, c) })
	}
	if len(sources) == 0 {
		log.Print("chưa cấu hình nguồn nào, chỉ chạy API")
	}

	srv := &http.Server{Addr: *addr, ReadHeaderTimeout: 10 * time.Second, Handler: (&api.Server{
		Pool: pool, Feed: feed.New(pool, templates), Users: users.New(pool), Runner: run, Hub: hub,
		ZentaoSecret: os.Getenv("ZENTAO_WEBHOOK_SECRET"), Done: ctx.Done(),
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
