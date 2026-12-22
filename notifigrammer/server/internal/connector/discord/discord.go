// Package discord finds mentions and replies in chosen Discord channels, live through the Gateway
// and again through the REST API. It does not ask for the message content intent.
package discord

import (
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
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
	Source    = "discord"
	epoch     = 1420070400000 // milliseconds; message ids count from here
	overlap   = time.Minute
	pageSize  = 100
	maxPages  = 10
	typeReply = 19
)

type Client struct {
	token    string
	channels []string
	api      string
	http     *http.Client

	mu    sync.Mutex
	known map[string]channel
}

type channel struct {
	Name    string `json:"name"`
	Guild   string `json:"guild_id"`
	fetched time.Time
}

// New watches the given channel ids, which the bot must be able to view.
func New(token string, channels []string) *Client {
	return NewAt("https://discord.com/api/v10", token, channels)
}

// NewAt is New with another API address, for tests.
func NewAt(api, token string, channels []string) *Client {
	return &Client{token: token, channels: channels, api: strings.TrimRight(api, "/"),
		http: &http.Client{Timeout: 20 * time.Second}, known: map[string]channel{}}
}

func (c *Client) Source() string   { return Source }
func (c *Client) Scopes() []string { return c.channels }

type cursor struct {
	After string `json:"after"`
}

func (c *Client) Start(now time.Time) json.RawMessage {
	b, _ := json.Marshal(cursor{strconv.FormatInt((now.UnixMilli()-epoch)<<22, 10)})
	return b
}

type user struct {
	ID         string `json:"id"`
	Username   string `json:"username"`
	GlobalName string `json:"global_name"`
}

type message struct {
	ID         string    `json:"id"`
	Channel    string    `json:"channel_id"`
	Type       int       `json:"type"`
	Author     user      `json:"author"`
	Mentions   []user    `json:"mentions"`
	Timestamp  time.Time `json:"timestamp"`
	Referenced *struct {
		Author user `json:"author"`
	} `json:"referenced_message"`
}

func (c *Client) Sync(ctx context.Context, req connector.Request) ([]connector.Event, json.RawMessage, error) {
	var cur cursor
	if err := json.Unmarshal(req.Cursor, &cur); err != nil {
		return nil, nil, fmt.Errorf("con trỏ hỏng: %w", err)
	}
	last, err := strconv.ParseInt(cur.After, 10, 64)
	if err != nil {
		return nil, nil, fmt.Errorf("con trỏ hỏng: %w", err)
	}
	ch, err := c.channel(ctx, req.Scope)
	if err != nil {
		return nil, nil, err
	}
	var events []connector.Event
	after := last - overlap.Milliseconds()<<22
	for range maxPages {
		var page []message
		q := url.Values{"after": {strconv.FormatInt(after, 10)}, "limit": {strconv.Itoa(pageSize)}}
		if err := c.get(ctx, "/channels/"+url.PathEscape(req.Scope)+"/messages?"+q.Encode(), &page); err != nil {
			return nil, nil, err
		}
		for _, m := range page {
			id, err := strconv.ParseInt(m.ID, 10, 64)
			if err != nil {
				return nil, nil, errors.New("Discord trả ID tin nhắn không đọc được")
			}
			after = max(after, id)
			events = append(events, fromMessage(m, ch)...)
		}
		if len(page) < pageSize {
			break
		}
	}
	slices.SortStableFunc(events, func(a, b connector.Event) int { return a.OccurredAt.Compare(b.OccurredAt) })
	next, err := json.Marshal(cursor{strconv.FormatInt(max(last, after), 10)})
	return events, next, err
}

// fromMessage splits one message by reason. Someone both replied to and mentioned gets the reply
// only.
func fromMessage(m message, ch channel) []connector.Event {
	base := connector.Event{
		ExternalID:   "message:" + m.ID,
		SubjectID:    m.Author.ID,
		SubjectLabel: cmp.Or(m.Author.GlobalName, m.Author.Username),
		ContextLabel: "#" + cmp.Or(ch.Name, m.Channel),
		Target:       map[string]string{"kind": "message", "id": m.ID, "channel": m.Channel, "guild": ch.Guild},
		GroupOn:      "channel:" + m.Channel,
		OccurredAt:   m.Timestamp,
	}
	var out []connector.Event
	replied := ""
	if m.Type == typeReply && m.Referenced != nil {
		replied = m.Referenced.Author.ID
		e := base
		e.Type, e.Recipients = "replied", []string{replied}
		out = append(out, e)
	}
	var mentioned []string
	for _, u := range m.Mentions {
		if u.ID != replied {
			mentioned = append(mentioned, u.ID)
		}
	}
	if len(mentioned) > 0 {
		e := base
		e.Type, e.Recipients = "mentioned", mentioned
		out = append(out, e)
	}
	return out
}

func (c *Client) channel(ctx context.Context, id string) (channel, error) {
	c.mu.Lock()
	old, ok := c.known[id]
	c.mu.Unlock()
	if ok && time.Since(old.fetched) < time.Hour {
		return old, nil
	}
	var ch channel
	if err := c.get(ctx, "/channels/"+url.PathEscape(id), &ch); err != nil {
		if ok {
			return old, nil
		}
		return ch, err
	}
	ch.fetched = time.Now()
	c.mu.Lock()
	c.known[id] = ch
	c.mu.Unlock()
	return ch, nil
}

func (c *Client) get(ctx context.Context, path string, out any) error {
	for attempt := 0; ; attempt++ {
		wait, err := c.try(ctx, path, out)
		if wait == 0 || attempt == 3 || wait > 30*time.Second {
			return err
		}
		if !sleep(ctx, wait) {
			return ctx.Err()
		}
	}
}

// try makes one request. When Discord limits the rate it also returns how long to wait. The
// response body never goes in an error: it can hold message content, and errors are stored.
func (c *Client) try(ctx context.Context, path string, out any) (time.Duration, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.api+path, nil)
	if err != nil {
		return 0, err
	}
	req.Header.Set("Authorization", "Bot "+c.token)
	req.Header.Set("User-Agent", "DiscordBot (https://localhost, 1.0)")
	res, err := c.http.Do(req)
	if err != nil {
		return 0, err
	}
	defer res.Body.Close()
	switch res.StatusCode {
	case http.StatusOK:
	case http.StatusTooManyRequests:
		seconds, _ := strconv.ParseFloat(res.Header.Get("Retry-After"), 64)
		return time.Duration(max(seconds, 0.5) * float64(time.Second)), errors.New("Discord giới hạn tần suất gọi")
	default:
		return 0, Refusal(res.StatusCode)
	}
	if err := json.NewDecoder(io.LimitReader(res.Body, 32<<20)).Decode(out); err != nil {
		return 0, errors.New("Discord trả JSON không đúng cấu trúc")
	}
	return 0, nil
}

func sleep(ctx context.Context, d time.Duration) bool {
	select {
	case <-ctx.Done():
		return false
	case <-time.After(d):
		return true
	}
}
