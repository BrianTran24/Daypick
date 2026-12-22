// Package zentao reads bug activity from ZenTao.
//
// What happened comes from the company activity feed (company-dynamic), which numbers every action
// and names accounts. Who should be told comes from the REST API (v1), which knows a bug's opener
// and assignee. ZenTao's webhook is not signed and names no recipient, so it is only a nudge.
package zentao

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/daypick/notifigrammer/internal/connector"
)

const (
	Source   = "zentao"
	window   = 50  // re-read this many actions, for ones that became visible late
	maxPages = 200 // each is at least 50 actions or a day
)

// Client reads one ZenTao. Checked against ZenTao ALM 21.6.beta.
type Client struct {
	base, login, password string
	products              []string
	loc                   *time.Location // ZenTao's own time zone
	http                  *http.Client

	mu    sync.Mutex
	token string
	feed  func(day string) string // path of the activity feed, once known

	requestType string // set together with feed
}

// New reads from the ZenTao at base, for example https://zentao.example.com. The account needs
// read access to the listed products and the privileges company-dynamic and bug-view. loc is the
// time zone ZenTao is configured with.
func New(base, login, password string, products []string, loc *time.Location) *Client {
	return &Client{base: strings.TrimRight(base, "/"), login: login, password: password,
		products: products, loc: loc, http: &http.Client{
			Timeout: 20 * time.Second,
			// An expired session is answered with a redirect to the sign-in page.
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		}}
}

func (c *Client) Source() string { return Source }

// Scopes is one: the feed covers the whole ZenTao and products are filtered here.
func (c *Client) Scopes() []string { return []string{"all"} }

// cursor remembers the newest action, and which of the ones just before it were seen, because
// two actions saved together can become visible out of order.
type cursor struct {
	Ready bool    `json:"ready"`
	Last  int64   `json:"last"`
	Seen  []int64 `json:"seen"`
}

// Start leaves the cursor unready: the first sync only notes where the feed is.
func (c *Client) Start(time.Time) json.RawMessage { return json.RawMessage(`{"ready":false}`) }

// action is one entry of the activity feed. Names and comments in the feed are not decoded.
type action struct {
	ID       text   `json:"id"`
	Object   string `json:"objectType"`
	ObjectID text   `json:"objectID"`
	Product  text   `json:"product"`
	Actor    string `json:"actor"` // an account; the REST API has only display names here
	Action   string `json:"action"`
	Date     string `json:"originalDate"`
	Extra    text   `json:"extra"`

	id int64
}

type bug struct {
	Product    text    `json:"product"`
	Name       string  `json:"productName"`
	OpenedBy   account `json:"openedBy"`
	AssignedTo account `json:"assignedTo"`
	Actions    []struct {
		ID      text `json:"id"`
		History []struct {
			Field string `json:"field"`
			New   string `json:"new"`
		} `json:"history"`
	} `json:"actions"`
}

// reassigned returns who an edit gave the bug to, which ZenTao does not log as "assigned", or "".
// The history has only a display name, so when several people share it the current assignee is
// used.
func (b bug) reassigned(action text, names map[string]string) string {
	for _, a := range b.Actions {
		if a.ID != action {
			continue
		}
		for _, h := range a.History {
			if h.Field != "assignedTo" {
				continue
			}
			var same []string
			for account, name := range names {
				if name == h.New {
					same = append(same, account)
				}
			}
			if len(same) == 1 {
				return same[0]
			}
			return b.AssignedTo.Account
		}
	}
	return ""
}

func (c *Client) Sync(ctx context.Context, req connector.Request) ([]connector.Event, json.RawMessage, error) {
	var cur cursor
	if err := json.Unmarshal(req.Cursor, &cur); err != nil {
		return nil, nil, fmt.Errorf("con trỏ hỏng: %w", err)
	}
	actions, names, err := c.activity(ctx, cur)
	if err != nil {
		return nil, nil, err
	}
	if len(actions) == 0 && cur.Ready {
		return nil, req.Cursor, nil
	}
	next := cursor{Ready: true, Last: cur.Last}
	for _, a := range actions {
		next.Last = max(next.Last, a.id)
	}
	for _, a := range actions {
		if a.id > next.Last-window {
			next.Seen = append(next.Seen, a.id)
		}
	}
	var events []connector.Event
	if cur.Ready {
		bugs := map[text]*bug{}
		for _, a := range actions {
			if a.id <= cur.Last-window || slices.Contains(cur.Seen, a.id) {
				continue
			}
			e, ok, err := c.event(ctx, a, names, bugs)
			if err != nil {
				return nil, nil, err
			}
			if ok {
				events = append(events, e)
			}
		}
	}
	b, err := json.Marshal(next)
	return events, b, err
}

// activity returns the feed's actions back to the cursor's window, oldest first, and the display
// name of each account.
func (c *Client) activity(ctx context.Context, cur cursor) ([]action, map[string]string, error) {
	found := map[int64]action{}
	var names map[string]string
	day := ""
	for page := 0; ; page++ {
		if page == maxPages {
			return nil, nil, errors.New("quá nhiều hoạt động ZenTao chưa đọc")
		}
		var res struct {
			Names  json.RawMessage `json:"accountPairs"`
			Groups json.RawMessage `json:"dateGroups"`
		}
		if err := c.dynamic(ctx, day, &res); err != nil {
			return nil, nil, err
		}
		if names == nil {
			names = map[string]string{}
			json.Unmarshal(res.Names, &names) // PHP writes an empty map as []
		}
		var groups map[string][]action
		if err := json.Unmarshal(res.Groups, &groups); err != nil && strings.TrimSpace(string(res.Groups)) != "[]" {
			return nil, nil, errors.New("ZenTao trả nhật ký không đúng cấu trúc")
		}
		var oldest int64
		var oldestDay string
		for _, g := range groups {
			for _, a := range g {
				id, err := strconv.ParseInt(string(a.ID), 10, 64)
				if err != nil || len(a.Date) < len(time.DateOnly) {
					return nil, nil, errors.New("ZenTao trả hoạt động không đọc được")
				}
				a.id = id
				found[id] = a
				if oldest == 0 || id < oldest {
					oldest = id
				}
				if d := a.Date[:len(time.DateOnly)]; oldestDay == "" || d < oldestDay {
					oldestDay = d
				}
			}
		}
		// A page always holds its last day in full, so the next one starts at the day before.
		if oldest == 0 || !cur.Ready || oldest <= cur.Last-window || oldestDay == day {
			break
		}
		day = oldestDay
	}
	out := make([]action, 0, len(found))
	for _, a := range found {
		out = append(out, a)
	}
	slices.SortFunc(out, func(a, b action) int { return cmp.Compare(a.id, b.id) })
	return out, names, nil
}

func (c *Client) event(ctx context.Context, a action, names map[string]string, bugs map[text]*bug) (e connector.Event, ok bool, err error) {
	verb := map[string]string{"assigned": "assigned", "edited": "assigned", "commented": "commented",
		"resolved": "resolved", "activated": "reopened", "closed": "closed"}[strings.ToLower(a.Action)]
	if a.Object != "bug" || verb == "" || !slices.ContainsFunc(strings.Split(string(a.Product), ","), c.watched) {
		return e, false, nil
	}
	b, known := bugs[a.ObjectID]
	if !known {
		b = &bug{}
		err := c.get(ctx, "/bugs/"+url.PathEscape(string(a.ObjectID)), b)
		if errors.Is(err, errRefused) {
			log.Printf("zentao: không đọc được bug %s (đã mất hoặc thiếu quyền bug-view), bỏ qua", a.ObjectID)
			b = nil
		} else if err != nil {
			return e, false, err
		}
		bugs[a.ObjectID] = b
	}
	if b == nil || !c.watched(string(b.Product)) {
		return e, false, nil
	}
	to := []string{b.AssignedTo.Account}
	switch strings.ToLower(a.Action) {
	case "assigned":
		// The action names its assignee; the bug only knows the current one.
		to = []string{cmp.Or(string(a.Extra), b.AssignedTo.Account)}
	case "edited":
		if to = []string{b.reassigned(a.ID, names)}; to[0] == "" {
			return e, false, nil
		}
	case "commented":
		to = append(to, b.OpenedBy.Account)
	case "resolved", "closed":
		to = []string{b.OpenedBy.Account}
	}
	at, err := time.ParseInLocation(time.DateTime, a.Date, c.loc)
	if err != nil {
		return e, false, errors.New("ZenTao trả ngày không đọc được")
	}
	if now := time.Now(); at.After(now) {
		at = now // clocks differ a little
	}
	return connector.Event{
		ExternalID:   "action:" + string(a.ID),
		Type:         verb,
		SubjectID:    a.Actor,
		SubjectLabel: cmp.Or(names[a.Actor], a.Actor),
		ObjectLabel:  "Bug #" + string(a.ObjectID),
		ContextLabel: cmp.Or(b.Name, "ZenTao"),
		Target:       map[string]string{"kind": "bug", "id": string(a.ObjectID)},
		GroupOn:      "bug:" + string(a.ObjectID),
		// ZenTao assigns closed bugs to an account called "closed".
		Recipients: slices.DeleteFunc(to, func(s string) bool { return s == "" || s == "closed" }),
		OccurredAt: at,
	}, true, nil
}

func (c *Client) watched(product string) bool { return slices.Contains(c.products, product) }

var (
	errRefused      = errors.New("ZenTao từ chối yêu cầu")
	errUnauthorized = errors.New("ZenTao từ chối phiên đăng nhập")
)

// get reads from the REST API.
func (c *Client) get(ctx context.Context, path string, out any) error {
	return c.signedIn(ctx, func() error { return c.do(ctx, http.MethodGet, "/api.php/v1"+path, nil, out) })
}

// dynamic reads one page of the activity feed: the newest, or what came before day.
func (c *Client) dynamic(ctx context.Context, day string, out any) error {
	return c.signedIn(ctx, func() error {
		if c.feed == nil {
			var conf struct {
				Type string `json:"requestType"`
			}
			if err := c.do(ctx, http.MethodGet, "/index.php?mode=getconfig", nil, &conf); err != nil {
				return fmt.Errorf("đọc cấu hình ZenTao: %w", err)
			}
			if conf.Type == "" {
				return errors.New("địa chỉ này không phải ZenTao")
			}
			c.feed, c.requestType = feedPath(conf.Type, c.loc), conf.Type
		}
		var res struct {
			Data string `json:"data"`
		}
		if err := c.do(ctx, http.MethodGet, c.feed(day), nil, &res); err != nil {
			return fmt.Errorf("nhật ký ZenTao (cần quyền company-dynamic): %w", err)
		}
		if json.Unmarshal([]byte(res.Data), out) != nil {
			return errors.New("ZenTao trả nhật ký không đúng cấu trúc")
		}
		return nil
	})
}

// feedPath follows ZenTao's requestType setting.
func feedPath(requestType string, loc *time.Location) func(day string) string {
	return func(day string) string {
		date := ""
		if t, err := time.ParseInLocation(time.DateOnly, day, loc); err == nil {
			date = strconv.FormatInt(t.Add(12*time.Hour).Unix(), 10)
		}
		if requestType == "GET" {
			return "/index.php?m=company&f=dynamic&t=json&browseType=all&date=" + date
		}
		path := "/company-dynamic-all.json"
		if date != "" {
			path = "/company-dynamic-all--0-" + date + "-next.json"
		}
		if requestType == "PATH_INFO2" {
			path = "/index.php" + path
		}
		return path
	}
}

func (c *Client) signedIn(ctx context.Context, call func() error) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.token != "" {
		if err := call(); !errors.Is(err, errUnauthorized) {
			return err
		}
		c.token = "" // expired
	}
	// One attempt only: ZenTao locks accounts that keep failing to sign in.
	if err := c.signIn(ctx); err != nil {
		return err
	}
	return call()
}

func (c *Client) signIn(ctx context.Context) error {
	body, _ := json.Marshal(map[string]string{"account": c.login, "password": c.password})
	var res struct {
		Token string `json:"token"`
	}
	if err := c.do(ctx, http.MethodPost, "/api.php/v1/tokens", body, &res); refused(err) {
		return ErrSignIn
	} else if err != nil {
		return fmt.Errorf("đăng nhập ZenTao: %w", err)
	}
	if res.Token == "" {
		return errors.New("đăng nhập ZenTao: không nhận được token")
	}
	c.token = res.Token
	return nil
}

// do never puts the response body in an error: it can hold bug content, and errors are stored.
func (c *Client) do(ctx context.Context, method, path string, body []byte, out any) error {
	req, err := http.NewRequestWithContext(ctx, method, c.base+path, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	if c.token != "" {
		req.Header.Set("Token", c.token)
		req.AddCookie(&http.Cookie{Name: "zentaosid", Value: c.token}) // the token is a session id
	}
	res, err := c.http.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	switch {
	case res.StatusCode == http.StatusUnauthorized, res.StatusCode/100 == 3:
		return errUnauthorized
	case res.StatusCode == http.StatusBadRequest, res.StatusCode == http.StatusNotFound:
		return errRefused // also how ZenTao answers for a missing bug
	case res.StatusCode >= 300:
		return fmt.Errorf("ZenTao trả mã %d", res.StatusCode)
	}
	if err := json.NewDecoder(io.LimitReader(res.Body, 32<<20)).Decode(out); err != nil {
		return errors.New("ZenTao trả JSON không đúng cấu trúc")
	}
	return nil
}

// text accepts a JSON string or number; ZenTao versions differ.
type text string

func (t *text) UnmarshalJSON(b []byte) error {
	var s string
	if json.Unmarshal(b, &s) == nil {
		*t = text(s) // also null, as ""
		return nil
	}
	var n json.Number
	if json.Unmarshal(b, &n) == nil {
		*t = text(n.String())
	}
	return nil
}

// account accepts an account name or a user object.
type account struct{ Account, Name string }

func (a *account) UnmarshalJSON(b []byte) error {
	var s string
	if json.Unmarshal(b, &s) == nil {
		a.Account = s
		return nil
	}
	var o struct {
		Account  string `json:"account"`
		Realname string `json:"realname"`
	}
	if json.Unmarshal(b, &o) == nil {
		a.Account, a.Name = o.Account, o.Realname
	}
	return nil
}
