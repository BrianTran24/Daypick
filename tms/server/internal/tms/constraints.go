package tms

import (
	"fmt"
	"regexp"
	"sort"
	"strings"
	"unicode/utf8"
)

// Constraints limit what a translation may look like. Nil fields are not checked. Constraints are
// stored per key, for every locale (Locale "") or for one locale; a locale's own value wins.
type Constraints struct {
	MinLength *int    `json:"minLength,omitempty"`
	MaxLength *int    `json:"maxLength,omitempty"`
	MaxLines  *int    `json:"maxLines,omitempty"`
	Pattern   *string `json:"pattern,omitempty"` // a Go regular expression the whole text must match
}

func (c Constraints) Empty() bool {
	return c.MinLength == nil && c.MaxLength == nil && c.MaxLines == nil && c.Pattern == nil
}

// Merge returns c with every field that override sets replaced.
func (c Constraints) Merge(override Constraints) Constraints {
	if override.MinLength != nil {
		c.MinLength = override.MinLength
	}
	if override.MaxLength != nil {
		c.MaxLength = override.MaxLength
	}
	if override.MaxLines != nil {
		c.MaxLines = override.MaxLines
	}
	if override.Pattern != nil {
		c.Pattern = override.Pattern
	}
	return c
}

// Check validates the constraints themselves.
func (c Constraints) Check() error {
	for name, v := range map[string]*int{"tối thiểu": c.MinLength, "tối đa": c.MaxLength, "số dòng tối đa": c.MaxLines} {
		if v != nil && *v < 0 {
			return fmt.Errorf("giá trị %s không được âm", name)
		}
	}
	if c.MinLength != nil && c.MaxLength != nil && *c.MinLength > *c.MaxLength {
		return fmt.Errorf("số ký tự tối thiểu (%d) lớn hơn tối đa (%d)", *c.MinLength, *c.MaxLength)
	}
	if c.MaxLines != nil && *c.MaxLines == 0 {
		return fmt.Errorf("số dòng tối đa phải từ 1 trở lên")
	}
	if c.Pattern != nil {
		if _, err := regexp.Compile(*c.Pattern); err != nil {
			return fmt.Errorf("mẫu (regex) không hợp lệ: %v", err)
		}
	}
	return nil
}

// Describe is a short human summary, e.g. "4–20 ký tự · 1 dòng".
func (c Constraints) Describe() string {
	var parts []string
	switch {
	case c.MinLength != nil && c.MaxLength != nil:
		parts = append(parts, fmt.Sprintf("%d–%d ký tự", *c.MinLength, *c.MaxLength))
	case c.MinLength != nil:
		parts = append(parts, fmt.Sprintf("≥ %d ký tự", *c.MinLength))
	case c.MaxLength != nil:
		parts = append(parts, fmt.Sprintf("≤ %d ký tự", *c.MaxLength))
	}
	if c.MaxLines != nil {
		parts = append(parts, fmt.Sprintf("≤ %d dòng", *c.MaxLines))
	}
	if c.Pattern != nil {
		parts = append(parts, "mẫu: "+*c.Pattern)
	}
	return strings.Join(parts, " · ")
}

var placeholderRE = regexp.MustCompile(`\{(\w+)\}`)

// Placeholders returns the distinct {name} placeholders of text, sorted.
func Placeholders(text string) []string {
	seen := map[string]bool{}
	var out []string
	for _, m := range placeholderRE.FindAllStringSubmatch(text, -1) {
		if !seen[m[1]] {
			seen[m[1]] = true
			out = append(out, m[1])
		}
	}
	sort.Strings(out)
	return out
}

// Length counts the characters a reader sees, without placeholders: "Xin chào {name}" has 9.
func Length(text string) int {
	return utf8.RuneCountInString(placeholderRE.ReplaceAllString(text, ""))
}

// Lines counts the lines of text.
func Lines(text string) int { return strings.Count(text, "\n") + 1 }

// Violation is one broken rule, written for the translator.
type Violation struct {
	Rule    string `json:"rule"`
	Message string `json:"message"`
}

// Validate checks a translation against the source's placeholders and the constraints.
func Validate(text string, sourcePlaceholders []string, c Constraints) []Violation {
	var out []Violation
	if strings.TrimSpace(text) == "" {
		return []Violation{{"empty", "Bản dịch đang trống."}}
	}
	got := Placeholders(text)
	want := append([]string(nil), sourcePlaceholders...)
	sort.Strings(want)
	if missing := diff(want, got); len(missing) > 0 {
		out = append(out, Violation{"placeholders", "Thiếu biến: " + braces(missing) + "."})
	}
	if extra := diff(got, want); len(extra) > 0 {
		out = append(out, Violation{"placeholders", "Biến không có trong bản gốc: " + braces(extra) + "."})
	}
	n := Length(text)
	if c.MinLength != nil && n < *c.MinLength {
		out = append(out, Violation{"minLength", fmt.Sprintf("Cần tối thiểu %d ký tự, hiện có %d.", *c.MinLength, n)})
	}
	if c.MaxLength != nil && n > *c.MaxLength {
		out = append(out, Violation{"maxLength", fmt.Sprintf("Tối đa %d ký tự, hiện có %d.", *c.MaxLength, n)})
	}
	if c.MaxLines != nil && Lines(text) > *c.MaxLines {
		out = append(out, Violation{"maxLines", fmt.Sprintf("Tối đa %d dòng, hiện có %d.", *c.MaxLines, Lines(text))})
	}
	if c.Pattern != nil {
		if re, err := regexp.Compile(`^(?:` + *c.Pattern + `)$`); err == nil && !re.MatchString(text) {
			out = append(out, Violation{"pattern", "Không khớp mẫu " + *c.Pattern + "."})
		}
	}
	return out
}

func diff(a, b []string) []string {
	in := map[string]bool{}
	for _, x := range b {
		in[x] = true
	}
	var out []string
	for _, x := range a {
		if !in[x] {
			out = append(out, x)
		}
	}
	return out
}

func braces(names []string) string {
	parts := make([]string, len(names))
	for i, n := range names {
		parts[i] = "{" + n + "}"
	}
	return strings.Join(parts, ", ")
}
