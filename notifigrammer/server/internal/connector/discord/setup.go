package discord

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/url"
)

// Refusal is the HTTP status of a request Discord turned down.
type Refusal int

func (r Refusal) Error() string { return fmt.Sprintf("Discord trả mã %d", int(r)) }

var (
	ErrToken   = errors.New("Discord không nhận mã bot này")
	ErrChannel = errors.New("bot không đọc được kênh; cần quyền View Channel và Read Message History")
	ErrUser    = errors.New("Discord không có người dùng với ID này")
)

type Channel struct{ ID, Name string }

// Channels lists the text channels of every server the bot was invited to.
func (c *Client) Channels(ctx context.Context) ([]Channel, error) {
	var guilds []struct {
		ID   string `json:"id"`
		Name string `json:"name"`
	}
	if err := c.get(ctx, "/users/@me/guilds", &guilds); err != nil {
		return nil, token(err)
	}
	var out []Channel
	for _, g := range guilds {
		var rows []struct {
			ID   string `json:"id"`
			Name string `json:"name"`
			Type int    `json:"type"`
		}
		if err := c.get(ctx, "/guilds/"+url.PathEscape(g.ID)+"/channels", &rows); err != nil {
			return nil, token(err)
		}
		for _, r := range rows {
			if r.Type == 0 || r.Type == 5 { // text and announcement channels
				out = append(out, Channel{r.ID, g.Name + " / #" + r.Name})
			}
		}
	}
	return out, nil
}

// Check reads every watched channel once.
func (c *Client) Check(ctx context.Context) error {
	for _, id := range c.channels {
		var rows []struct{}
		err := c.get(ctx, "/channels/"+url.PathEscape(id)+"/messages?limit=1", &rows)
		var r Refusal
		if errors.As(err, &r) && (r == http.StatusForbidden || r == http.StatusNotFound) {
			return ErrChannel
		} else if err != nil {
			return token(err)
		}
	}
	return nil
}

// User returns the name of the person with this id.
func (c *Client) User(ctx context.Context, id string) (string, error) {
	var u user
	err := c.get(ctx, "/users/"+url.PathEscape(id), &u)
	var r Refusal
	if errors.As(err, &r) && (r == http.StatusNotFound || r == http.StatusBadRequest) {
		return "", ErrUser
	} else if err != nil {
		return "", token(err)
	}
	return cmp.Or(u.GlobalName, u.Username), nil
}

func token(err error) error {
	var r Refusal
	if errors.As(err, &r) && r == http.StatusUnauthorized {
		return ErrToken
	}
	return err
}

// MessageURL is where a message opens.
func MessageURL(guild, channel, id string) string {
	return "https://discord.com/channels/" + url.PathEscape(cmp.Or(guild, "@me")) + "/" + url.PathEscape(channel) + "/" + url.PathEscape(id)
}
