package tms

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
)

// ArbEntry is one message read from an ARB file, in file order.
type ArbEntry struct {
	Key          string
	Text         string
	Description  string
	Placeholders []string // names declared in "@key".placeholders, in file order
	Source       string   // "x-source": the source text a translation was made from, if recorded
	Constraints  Constraints
}

// ParseARB reads an ARB file. It keeps the order of the messages and reads the TMS extension
// "x-constraints" ({"minLength":4,"maxLength":20,"maxLines":1,"pattern":"…"}) from each "@key".
func ParseARB(data []byte) (string, []ArbEntry, error) {
	dec := json.NewDecoder(bytes.NewReader(bytes.TrimPrefix(data, []byte("\xef\xbb\xbf"))))
	dec.UseNumber()
	tok, err := dec.Token()
	if err != nil {
		return "", nil, err
	}
	if d, ok := tok.(json.Delim); !ok || d != '{' {
		return "", nil, errors.New("tệp ARB phải là một đối tượng JSON")
	}
	type meta struct {
		Description  string       `json:"description"`
		Placeholders orderedKeys  `json:"placeholders"`
		Source       string       `json:"x-source"`
		Constraints  *Constraints `json:"x-constraints"`
	}
	var locale string
	var entries []ArbEntry
	index := map[string]int{}
	metas := map[string]meta{}
	for dec.More() {
		tok, err := dec.Token()
		if err != nil {
			return "", nil, err
		}
		name, _ := tok.(string)
		var raw json.RawMessage
		if err := dec.Decode(&raw); err != nil {
			return "", nil, fmt.Errorf("%s: %w", name, err)
		}
		switch {
		case name == "@@locale":
			if err := json.Unmarshal(raw, &locale); err != nil {
				return "", nil, fmt.Errorf("@@locale: %w", err)
			}
		case strings.HasPrefix(name, "@@"):
			// other global attributes (@@last_modified, @@context …) are ignored
		case strings.HasPrefix(name, "@"):
			var m meta
			if err := json.Unmarshal(raw, &m); err != nil {
				return "", nil, fmt.Errorf("%s: %w", name, err)
			}
			metas[name[1:]] = m
		default:
			var text string
			if err := json.Unmarshal(raw, &text); err != nil {
				return "", nil, fmt.Errorf("%s: giá trị phải là chuỗi", name)
			}
			if _, dup := index[name]; dup {
				return "", nil, fmt.Errorf("khoá %s bị lặp", name)
			}
			index[name] = len(entries)
			entries = append(entries, ArbEntry{Key: name, Text: text})
		}
	}
	if _, err := dec.Token(); err != nil {
		return "", nil, err
	}
	if _, err := dec.Token(); err != io.EOF {
		return "", nil, errors.New("có dữ liệu thừa sau đối tượng JSON")
	}
	for key, m := range metas {
		i, ok := index[key]
		if !ok {
			continue
		}
		e := &entries[i]
		e.Description = m.Description
		e.Placeholders = m.Placeholders
		e.Source = m.Source
		if m.Constraints != nil {
			if err := m.Constraints.Check(); err != nil {
				return "", nil, fmt.Errorf("@%s x-constraints: %v", key, err)
			}
			e.Constraints = *m.Constraints
		}
	}
	return locale, entries, nil
}

// orderedKeys reads the keys of a JSON object in order.
type orderedKeys []string

func (o *orderedKeys) UnmarshalJSON(b []byte) error {
	dec := json.NewDecoder(bytes.NewReader(b))
	tok, err := dec.Token()
	if err != nil {
		return err
	}
	if tok == nil {
		return nil
	}
	if d, ok := tok.(json.Delim); !ok || d != '{' {
		return errors.New("placeholders phải là đối tượng")
	}
	for dec.More() {
		tok, err := dec.Token()
		if err != nil {
			return err
		}
		*o = append(*o, tok.(string))
		var skip json.RawMessage
		if err := dec.Decode(&skip); err != nil {
			return err
		}
	}
	return nil
}

// ArbMessage is one message to write.
type ArbMessage struct {
	Key          string
	Text         string
	Description  string
	Placeholders []string
}

// BuildARB writes an ARB file. The template (source language) file also gets each message's
// description and placeholders, which Flutter's gen-l10n reads from it. Text is not HTML-escaped.
func BuildARB(locale string, msgs []ArbMessage, template bool) []byte {
	var b bytes.Buffer
	b.WriteString("{\n  \"@@locale\": ")
	b.Write(jsonString(locale))
	for _, m := range msgs {
		b.WriteString(",\n  ")
		b.Write(jsonString(m.Key))
		b.WriteString(": ")
		b.Write(jsonString(m.Text))
		if !template || (m.Description == "" && len(m.Placeholders) == 0) {
			continue
		}
		b.WriteString(",\n  ")
		b.Write(jsonString("@" + m.Key))
		b.WriteString(": {")
		sep := "\n"
		if m.Description != "" {
			b.WriteString(sep + "    \"description\": ")
			b.Write(jsonString(m.Description))
			sep = ",\n"
		}
		if len(m.Placeholders) > 0 {
			b.WriteString(sep + "    \"placeholders\": {")
			for i, p := range m.Placeholders {
				if i > 0 {
					b.WriteString(",")
				}
				b.WriteString("\n      ")
				b.Write(jsonString(p))
				b.WriteString(": {\n        \"type\": \"String\"\n      }")
			}
			b.WriteString("\n    }")
		}
		b.WriteString("\n  }")
	}
	b.WriteString("\n}\n")
	return b.Bytes()
}

func jsonString(s string) []byte {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(s)
	return bytes.TrimRight(b.Bytes(), "\n")
}
