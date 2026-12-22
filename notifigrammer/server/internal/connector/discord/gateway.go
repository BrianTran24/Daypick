package discord

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"math/rand/v2"
	"slices"
	"strings"
	"sync/atomic"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"

	"github.com/daypick/notifigrammer/internal/connector"
)

const (
	opDispatch       = 0
	opHeartbeat      = 1
	opIdentify       = 2
	opResume         = 6
	opReconnect      = 7
	opInvalidSession = 9
	opHello          = 10
	opHeartbeatAck   = 11

	intents = 1<<0 | 1<<9 // GUILDS, GUILD_MESSAGES
)

// fatalCodes are closes that reconnecting cannot fix: a bad token, shard, version or intent.
var fatalCodes = []websocket.StatusCode{4004, 4010, 4011, 4012, 4013, 4014}

type frame struct {
	Op   int             `json:"op"`
	Data json.RawMessage `json:"d"`
	Seq  *int64          `json:"s"`
	Type string          `json:"t"`
}

type session struct {
	id, url string       // empty id: start a new session
	seq     atomic.Int64 // 0 before the first event
}

// Run keeps a Gateway connection open, resuming the session when Discord allows it.
func (c *Client) Run(ctx context.Context, emit func(context.Context, connector.Event) error) error {
	s := &session{}
	wait := time.Second
	for {
		started := time.Now()
		err := c.connect(ctx, s, emit)
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if slices.Contains(fatalCodes, websocket.CloseStatus(err)) {
			return err
		}
		if time.Since(started) > time.Minute {
			wait = time.Second
		}
		log.Printf("discord: nối lại Gateway sau %s: %v", wait, err)
		if !sleep(ctx, wait+rand.N(time.Second)) {
			return ctx.Err()
		}
		wait = min(wait*2, time.Minute)
	}
}

func (c *Client) connect(ctx context.Context, s *session, emit func(context.Context, connector.Event) error) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	address := s.url
	if s.id == "" {
		var g struct {
			URL string `json:"url"`
		}
		if err := c.get(ctx, "/gateway/bot", &g); err != nil {
			return err
		}
		address = g.URL
	}
	ws, _, err := websocket.Dial(ctx, strings.TrimRight(address, "/")+"/?v=10&encoding=json", nil)
	if err != nil {
		s.id = "" // the resume address may be stale
		return err
	}
	// Any code except 1000 and 1001 keeps the session resumable.
	defer ws.Close(4000, "")
	ws.SetReadLimit(32 << 20)

	acked := &atomic.Bool{}
	acked.Store(true)
	for {
		var f frame
		if err := wsjson.Read(ctx, ws, &f); err != nil {
			if code := websocket.CloseStatus(err); code == 4007 || code == 4009 {
				s.id = ""
			}
			return err
		}
		switch f.Op {
		case opHello:
			var hello struct {
				Interval int64 `json:"heartbeat_interval"`
			}
			if err := json.Unmarshal(f.Data, &hello); err != nil || hello.Interval <= 0 {
				return errors.New("HELLO không hợp lệ")
			}
			if err := c.greet(ctx, ws, s); err != nil {
				return err
			}
			go beat(ctx, ws, s, acked, time.Duration(hello.Interval)*time.Millisecond, cancel)
		case opHeartbeat:
			if err := heartbeat(ctx, ws, s); err != nil {
				return err
			}
		case opHeartbeatAck:
			acked.Store(true)
		case opReconnect:
			return errors.New("Discord yêu cầu nối lại")
		case opInvalidSession:
			var resumable bool
			if json.Unmarshal(f.Data, &resumable) != nil || !resumable {
				s.id = ""
			}
			return errors.New("phiên Gateway hết hiệu lực")
		case opDispatch:
			if err := c.dispatch(ctx, s, f, emit); err != nil {
				return err
			}
			// Only now, so a resume replays an event that was interrupted.
			if f.Seq != nil {
				s.seq.Store(*f.Seq)
			}
		}
	}
}

func (c *Client) greet(ctx context.Context, ws *websocket.Conn, s *session) error {
	if s.id != "" {
		return send(ctx, ws, opResume, map[string]any{"token": c.token, "session_id": s.id, "seq": s.seq.Load()})
	}
	s.seq.Store(0)
	return send(ctx, ws, opIdentify, map[string]any{"token": c.token, "intents": intents,
		"properties": map[string]string{"os": "linux", "browser": "notifigrammer", "device": "notifigrammer"}})
}

func (c *Client) dispatch(ctx context.Context, s *session, f frame, emit func(context.Context, connector.Event) error) error {
	switch f.Type {
	case "READY":
		var r struct {
			Session string `json:"session_id"`
			URL     string `json:"resume_gateway_url"`
		}
		if json.Unmarshal(f.Data, &r) != nil || r.Session == "" {
			return errors.New("READY không hợp lệ")
		}
		s.id, s.url = r.Session, r.URL
		log.Print("discord: đã nối Gateway")
	case "MESSAGE_CREATE":
		var m message
		if json.Unmarshal(f.Data, &m) != nil {
			log.Print("discord: bỏ qua tin nhắn không đọc được")
			return nil
		}
		if !slices.Contains(c.channels, m.Channel) || (len(m.Mentions) == 0 && m.Type != typeReply) {
			return nil
		}
		ch, err := c.channel(ctx, m.Channel)
		if err != nil {
			log.Printf("discord: để sync bù một tin nhắn: %v", err)
			return nil
		}
		for _, e := range fromMessage(m, ch) {
			if err := emit(ctx, e); err != nil {
				log.Printf("discord: để sync bù một tin nhắn: %v", err)
			}
		}
	}
	return nil
}

// beat sends heartbeats and drops the connection when one goes unanswered.
func beat(ctx context.Context, ws *websocket.Conn, s *session, acked *atomic.Bool, every time.Duration, stop func()) {
	defer stop()
	if !sleep(ctx, time.Duration(rand.Float64()*float64(every))) {
		return
	}
	for {
		if !acked.Swap(false) || heartbeat(ctx, ws, s) != nil || !sleep(ctx, every) {
			return
		}
	}
}

func heartbeat(ctx context.Context, ws *websocket.Conn, s *session) error {
	if n := s.seq.Load(); n > 0 {
		return send(ctx, ws, opHeartbeat, n)
	}
	return send(ctx, ws, opHeartbeat, nil)
}

func send(ctx context.Context, ws *websocket.Conn, op int, data any) error {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	return wsjson.Write(ctx, ws, map[string]any{"op": op, "d": data})
}
