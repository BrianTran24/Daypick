package service

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"time"

	"github.com/daypick/tms/internal/tms"
)

// Manifest tells the app what the latest release is and which languages it can download.
type Manifest struct {
	Project      string             `json:"project"`
	Release      int                `json:"release"`
	PublishedAt  time.Time          `json:"publishedAt"`
	SourceLocale string             `json:"sourceLocale"`
	Languages    []ManifestLanguage `json:"languages"`
}

// ManifestLanguage describes one bundle. The app checks the bundle against SHA256, so signing the
// manifest covers the bundles too.
type ManifestLanguage struct {
	Code    string `json:"code"`
	Name    string `json:"name"`
	Percent int    `json:"percent"`
	Size    int    `json:"size"`
	SHA256  string `json:"sha256"`
}

// Bundle is the texts of one language in one release. Keys without an approved translation are
// left out; the app shows English for them.
type Bundle struct {
	Locale  string            `json:"locale"`
	Release int               `json:"release"`
	Strings map[string]string `json:"strings"`
}

// Manifest describes the latest release. It returns ErrNotFound when nothing has been published.
func (s *Service) Manifest(ctx context.Context, p tms.Project) (Manifest, error) {
	rel, err := s.LatestRelease(ctx, p)
	if err != nil {
		return Manifest{}, err
	}
	contents, err := s.ReleaseContents(ctx, rel)
	if err != nil {
		return Manifest{}, err
	}
	locales, err := s.Locales(ctx, p)
	if err != nil {
		return Manifest{}, err
	}
	m := Manifest{Project: p.Slug, Release: rel.Number, PublishedAt: rel.PublishedAt.UTC(), SourceLocale: p.SourceLocale, Languages: []ManifestLanguage{}}
	for _, l := range locales {
		if !offered(p, l) {
			continue
		}
		data, count := bundle(p, rel, contents, l.Code)
		if count == 0 {
			continue
		}
		sum := sha256.Sum256(data)
		m.Languages = append(m.Languages, ManifestLanguage{Code: l.Code, Name: l.Name, Percent: count * 100 / len(contents), Size: len(data), SHA256: hex.EncodeToString(sum[:])})
	}
	return m, nil
}

// BundleFile returns the bundle of a language the app may download, always with the same bytes.
func (s *Service) BundleFile(ctx context.Context, p tms.Project, number int, locale string) ([]byte, error) {
	locales, err := s.Locales(ctx, p)
	if err != nil {
		return nil, err
	}
	for _, l := range locales {
		if l.Code != locale || !offered(p, l) {
			continue
		}
		rel, err := s.Release(ctx, p, number)
		if err != nil {
			return nil, err
		}
		contents, err := s.ReleaseContents(ctx, rel)
		if err != nil {
			return nil, err
		}
		data, count := bundle(p, rel, contents, locale)
		if count == 0 {
			return nil, ErrNotFound
		}
		return data, nil
	}
	return nil, ErrNotFound
}

func offered(p tms.Project, l tms.Locale) bool {
	return l.Code == p.SourceLocale || l.Enabled && l.Downloadable
}

func bundle(p tms.Project, rel tms.Release, contents []Shipped, locale string) ([]byte, int) {
	b := Bundle{Locale: locale, Release: rel.Number, Strings: map[string]string{}}
	for _, c := range contents {
		if locale == p.SourceLocale {
			b.Strings[c.Key] = c.Source
		} else if t, ok := c.Texts[locale]; ok {
			b.Strings[c.Key] = t
		}
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf) // writes map keys in order
	enc.SetEscapeHTML(false)
	_ = enc.Encode(b)
	return buf.Bytes(), len(b.Strings)
}
