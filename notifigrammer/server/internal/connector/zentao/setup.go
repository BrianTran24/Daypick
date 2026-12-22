package zentao

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"time"
)

// Why a connection cannot be set up.
var (
	ErrSignIn = errors.New("ZenTao không nhận tài khoản hoặc mật khẩu này")
	ErrDenied = errors.New("tài khoản ZenTao thiếu quyền company-dynamic")
)

type Product struct{ ID, Name string }

// Products lists what the account can see.
func (c *Client) Products(ctx context.Context) ([]Product, error) {
	const size, most = 200, 25
	var out []Product
	for page := 1; page <= most; page++ {
		var res struct {
			Total    int `json:"total"`
			Products []struct {
				ID   text   `json:"id"`
				Name string `json:"name"`
			} `json:"products"`
		}
		if err := c.get(ctx, fmt.Sprintf("/products?limit=%d&page=%d", size, page), &res); err != nil {
			return nil, err
		}
		for _, p := range res.Products {
			out = append(out, Product{string(p.ID), p.Name})
		}
		if len(res.Products) == 0 || len(out) >= res.Total {
			break
		}
	}
	return out, nil
}

// Check signs in and reads the activity feed once. It returns ZenTao's requestType, which decides
// how addresses look.
func (c *Client) Check(ctx context.Context) (requestType string, err error) {
	var page struct{}
	if err := c.dynamic(ctx, "", &page); err != nil {
		var network *url.Error
		if errors.Is(err, ErrSignIn) || errors.As(err, &network) || c.feed == nil {
			return "", err
		}
		return "", ErrDenied
	}
	return c.requestType, nil
}

// Me signs in and returns the account as ZenTao writes it, and the person's name.
func (c *Client) Me(ctx context.Context) (account, name string, err error) {
	var res struct {
		Profile struct {
			Account  string `json:"account"`
			Realname string `json:"realname"`
		} `json:"profile"`
	}
	if err := c.get(ctx, "/user", &res); err != nil {
		return "", "", err
	}
	if res.Profile.Account == "" {
		return "", "", errors.New("ZenTao không cho biết tài khoản")
	}
	return res.Profile.Account, res.Profile.Realname, nil
}

// BugURL is the page of a bug.
func BugURL(base, requestType, id string) string {
	base = strings.TrimRight(base, "/")
	switch requestType {
	case "GET":
		return base + "/index.php?m=bug&f=view&bugID=" + url.QueryEscape(id)
	case "PATH_INFO2":
		return base + "/index.php/bug-view-" + url.PathEscape(id) + ".html"
	}
	return base + "/bug-view-" + url.PathEscape(id) + ".html"
}

// SetupTimeout bounds one check made while a person waits.
const SetupTimeout = 25 * time.Second

// refused reports an answer that means the sign-in itself was turned down.
func refused(err error) bool {
	return errors.Is(err, errRefused) || errors.Is(err, errUnauthorized)
}
