package web

import (
	"fmt"
	"html/template"
	"strings"
	"time"

	"github.com/daypick/tms/internal/service"
	"github.com/daypick/tms/internal/tms"
)

var vietnam = func() *time.Location {
	if loc, err := time.LoadLocation("Asia/Ho_Chi_Minh"); err == nil {
		return loc
	}
	return time.FixedZone("ICT", 7*3600)
}()

var stateLabels = map[service.State]string{
	service.StateMissing:  "Chưa dịch",
	service.StatePending:  "Chờ duyệt",
	service.StateRejected: "Bị trả lại",
	service.StateOutdated: "Nguồn đã đổi",
	service.StateApproved: "Đã duyệt",
}

var statusLabels = map[tms.Status]string{
	tms.StatusPending:  "Chờ duyệt",
	tms.StatusApproved: "Đã duyệt",
	tms.StatusRejected: "Bị trả lại",
}

var roleLabels = map[tms.Role]string{
	tms.RoleAdmin:      "Quản trị",
	tms.RoleOperator:   "Vận hành",
	tms.RoleTranslator: "Phiên dịch viên",
}

func fmtTime(t time.Time) string {
	if t.IsZero() {
		return ""
	}
	return t.In(vietnam).Format("02/01/2006 15:04")
}

var funcs = template.FuncMap{
	"stateLabel":  func(s service.State) string { return stateLabels[s] },
	"statusLabel": func(s tms.Status) string { return statusLabels[s] },
	"roleLabel":   func(r tms.Role) string { return roleLabels[r] },
	"roles":       func() []tms.Role { return []tms.Role{tms.RoleTranslator, tms.RoleOperator, tms.RoleAdmin} },
	"time":        fmtTime,
	"timep": func(t *time.Time) string {
		if t == nil {
			return ""
		}
		return fmtTime(*t)
	},
	"describe": func(c tms.Constraints) string { return c.Describe() },
	"intval": func(p *int) string {
		if p == nil {
			return ""
		}
		return fmt.Sprint(*p)
	},
	"strval": func(p *string) string {
		if p == nil {
			return ""
		}
		return *p
	},
	"length": tms.Length,
	"lines":  tms.Lines,
	"join":   strings.Join,
	"braces": func(names []string) string {
		parts := make([]string, len(names))
		for i, n := range names {
			parts[i] = "{" + n + "}"
		}
		return strings.Join(parts, " ")
	},
	"has": func(list []string, v string) bool {
		for _, x := range list {
			if x == v {
				return true
			}
		}
		return false
	},
	"outdated": func(t tms.TranslationVersion, current int) bool { return t.Outdated(current) },
	"add":      func(a, b int) int { return a + b },
	"dict3": func(pairs ...any) map[string]any {
		m := map[string]any{}
		for i := 0; i+1 < len(pairs); i += 2 {
			m[pairs[i].(string)] = pairs[i+1]
		}
		return m
	},
	"truncate": func(s string, n int) string {
		r := []rune(s)
		if len(r) <= n {
			return s
		}
		return string(r[:n]) + "…"
	},
	"localeName": func(locales []tms.Locale, code string) string {
		for _, l := range locales {
			if l.Code == code && l.Name != "" {
				return l.Name
			}
		}
		return code
	},
}
