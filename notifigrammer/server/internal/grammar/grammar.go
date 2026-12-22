// Package grammar turns a group of events into a sentence in the reader's language.
package grammar

import (
	"context"
	"regexp"
	"strconv"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// Segment is a run of text; clients emphasise subject, object and context.
type Segment struct {
	Role string `json:"role"`
	Text string `json:"text"`
}

// Sentence is what a template can mention. Subjects holds the most recent people, newest first.
type Sentence struct {
	Source, Event, Locale string
	Subjects              []string
	Actors                int // distinct people in the group
	Object, Context       string
}

type key struct{ source, event, locale, form string }

type Templates map[key]string

func Load(ctx context.Context, pool *pgxpool.Pool) (Templates, error) {
	rows, err := pool.Query(ctx, "SELECT source_type, event_type, locale, form, body FROM notification_templates")
	if err != nil {
		return nil, err
	}
	t := Templates{}
	var k key
	var body string
	_, err = pgx.ForEachRow(rows, []any{&k.source, &k.event, &k.locale, &k.form, &body}, func() error {
		t[k] = body
		return nil
	})
	return t, err
}

var placeholder = regexp.MustCompile(`\{(\w+)\}`)

// Render picks the template by number of people, falling back to English and then to the general
// template.
func (t Templates) Render(s Sentence) []Segment {
	form := "many"
	switch {
	case s.Actors <= 1:
		form = "one"
	case s.Actors == 2:
		form = "two"
	}
	var body string
	for _, k := range []key{
		{s.Source, s.Event, s.Locale, form}, {s.Source, s.Event, "en", form},
		{"*", "*", s.Locale, form}, {"*", "*", "en", form},
	} {
		if body = t[k]; body != "" {
			break
		}
	}
	subject := func(i int) string {
		if i < len(s.Subjects) {
			return s.Subjects[i]
		}
		return ""
	}
	var out []Segment
	add := func(role, text string) {
		if text != "" {
			out = append(out, Segment{role, text})
		}
	}
	last := 0
	for _, m := range placeholder.FindAllStringSubmatchIndex(body, -1) {
		add("text", body[last:m[0]])
		last = m[1]
		switch body[m[2]:m[3]] {
		case "subject":
			add("subject", subject(0))
		case "subject2":
			add("subject", subject(1))
		case "others":
			add("text", strconv.Itoa(s.Actors-1))
		case "total":
			add("text", strconv.Itoa(s.Actors))
		case "object":
			add("object", s.Object)
		case "context":
			add("context", s.Context)
		}
	}
	add("text", body[last:])
	return out
}
