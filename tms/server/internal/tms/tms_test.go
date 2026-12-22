package tms

import (
	"reflect"
	"strings"
	"testing"
)

func ptr[T any](v T) *T { return &v }

func rules(vs []Violation) []string {
	var out []string
	for _, v := range vs {
		out = append(out, v.Rule)
	}
	return out
}

func TestLengthIgnoresPlaceholders(t *testing.T) {
	cases := map[string]int{
		"Xin chào {name}":    9,
		"{a}{b}":             0,
		"看板":                 2,
		"Đã lưu {count} mục": 11,
		"emoji 👍":            7,
	}
	for text, want := range cases {
		if got := Length(text); got != want {
			t.Errorf("Length(%q) = %d, want %d", text, got, want)
		}
	}
}

func TestPlaceholders(t *testing.T) {
	got := Placeholders("{b} và {a}, rồi {b}")
	if !reflect.DeepEqual(got, []string{"a", "b"}) {
		t.Fatalf("got %v", got)
	}
}

func TestValidateLengthBounds(t *testing.T) {
	c := Constraints{MinLength: ptr(4), MaxLength: ptr(20)}
	if v := Validate("Lưu", nil, c); !reflect.DeepEqual(rules(v), []string{"minLength"}) {
		t.Errorf("3 characters: %v", v)
	}
	if v := Validate("Lưu lại", nil, c); len(v) != 0 {
		t.Errorf("7 characters: %v", v)
	}
	if v := Validate(strings.Repeat("a", 21), nil, c); !reflect.DeepEqual(rules(v), []string{"maxLength"}) {
		t.Errorf("21 characters: %v", v)
	}
	// placeholders do not count: 4 visible characters plus {name}
	if v := Validate("Chào {name}", []string{"name"}, Constraints{MaxLength: ptr(5)}); len(v) != 0 {
		t.Errorf("placeholder counted: %v", v)
	}
}

func TestValidatePlaceholdersLinesPattern(t *testing.T) {
	v := Validate("Xin chào {user}", []string{"name"}, Constraints{})
	if !reflect.DeepEqual(rules(v), []string{"placeholders", "placeholders"}) {
		t.Errorf("placeholders: %v", v)
	}
	if v := Validate("a\nb", nil, Constraints{MaxLines: ptr(1)}); !reflect.DeepEqual(rules(v), []string{"maxLines"}) {
		t.Errorf("lines: %v", v)
	}
	if v := Validate("ABC", nil, Constraints{Pattern: ptr("[a-z]+")}); !reflect.DeepEqual(rules(v), []string{"pattern"}) {
		t.Errorf("pattern: %v", v)
	}
	if v := Validate("  ", nil, Constraints{}); !reflect.DeepEqual(rules(v), []string{"empty"}) {
		t.Errorf("empty: %v", v)
	}
}

func TestConstraintsCheckAndMerge(t *testing.T) {
	if err := (Constraints{MinLength: ptr(5), MaxLength: ptr(4)}).Check(); err == nil {
		t.Error("min > max accepted")
	}
	if err := (Constraints{Pattern: ptr("(")}).Check(); err == nil {
		t.Error("bad regex accepted")
	}
	if err := (Constraints{MaxLines: ptr(0)}).Check(); err == nil {
		t.Error("0 lines accepted")
	}
	shared := Constraints{MinLength: ptr(4), MaxLength: ptr(20)}
	own := Constraints{MaxLength: ptr(10)}
	m := shared.Merge(own)
	if *m.MinLength != 4 || *m.MaxLength != 10 {
		t.Errorf("merge: %s", m.Describe())
	}
	if got := shared.Describe(); got != "4–20 ký tự" {
		t.Errorf("describe: %q", got)
	}
}

func TestParseARBKeepsOrderAndReadsConstraints(t *testing.T) {
	data := []byte("\xef\xbb\xbf" + `{
  "@@locale": "en",
  "zeta": "Last {name}",
  "@zeta": {"description": "z", "placeholders": {"name": {"type": "String"}}, "x-constraints": {"minLength": 4, "maxLength": 20}},
  "alpha": "First",
  "@alpha": {"x-source": "First"},
  "@@x-ignored": 1
}`)
	locale, entries, err := ParseARB(data)
	if err != nil {
		t.Fatal(err)
	}
	if locale != "en" || len(entries) != 2 || entries[0].Key != "zeta" || entries[1].Key != "alpha" {
		t.Fatalf("got %s %+v", locale, entries)
	}
	z := entries[0]
	if z.Description != "z" || !reflect.DeepEqual(z.Placeholders, []string{"name"}) || *z.Constraints.MinLength != 4 || *z.Constraints.MaxLength != 20 {
		t.Errorf("zeta: %+v", z)
	}
	if entries[1].Source != "First" || !entries[1].Constraints.Empty() {
		t.Errorf("alpha: %+v", entries[1])
	}
}

func TestParseARBErrors(t *testing.T) {
	for _, data := range []string{`[]`, `{"a": 1}`, `{"a": "x", "a": "y"}`, `{"a": "x", "@a": {"x-constraints": {"minLength": 5, "maxLength": 1}}}`, `{"a": "x"} {}`} {
		if _, _, err := ParseARB([]byte(data)); err == nil {
			t.Errorf("accepted %s", data)
		}
	}
}

func TestBuildARBRoundTrip(t *testing.T) {
	msgs := []ArbMessage{
		{Key: "b", Text: "<b> & \"q\" {n}", Description: "d", Placeholders: []string{"n"}},
		{Key: "a", Text: "Xin chào"},
	}
	out := BuildARB("vi", msgs, true)
	if !strings.Contains(string(out), `"<b> & \"q\" {n}"`) {
		t.Errorf("HTML escaped or wrong: %s", out)
	}
	locale, entries, err := ParseARB(out)
	if err != nil {
		t.Fatal(err)
	}
	if locale != "vi" || len(entries) != 2 || entries[0].Key != "b" || entries[0].Text != msgs[0].Text ||
		entries[0].Description != "d" || !reflect.DeepEqual(entries[0].Placeholders, []string{"n"}) || entries[1].Text != "Xin chào" {
		t.Errorf("round trip: %s %+v", locale, entries)
	}
	if strings.Contains(string(BuildARB("vi", msgs, false)), "@b") {
		t.Error("non-template file has metadata")
	}
}
