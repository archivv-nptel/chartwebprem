package chartwebprem

import "context"

type Account struct {
	AccountId int32 `json:"account_id"`
}

type Page struct {
	AccountId int32 `json:"account_id"`
	AfterId   int32 `json:"after_id"`
	Limit     int32 `json:"limit"`
}

type Change struct {
	AccountId      int32  `json:"account_id"`
	Id             int32  `json:"id"`
	ExpectedStatus string `json:"expected_status"`
	Status         string `json:"status"`
	RequestKey     string `json:"request_key"`
}

type Entry struct {
	Id     int32  `json:"id"`
	Label  string `json:"label"`
	Status string `json:"status"`
}

type Results struct {
	Items       []Entry `json:"items"`
	NextAfterId int32   `json:"next_after_id"`
}

type Updated struct {
	Id     int32  `json:"id"`
	Status string `json:"status"`
}

type Grant struct {
	Name      string   `json:"name"`
	Scopes    []string `json:"scopes"`
	ExpiresAt uint32   `json:"expires_at"`
}

func (c Client) ListCampaigns(ctx context.Context, data Page) (Results, error) {
	var out Results
	err := c.post(ctx, "/api/v2/chartwebprem/sdk/v1/list_campaigns", data, &out)
	return out, err
}

func (c Client) ListConversations(ctx context.Context, data Page) (Results, error) {
	var out Results
	err := c.post(ctx, "/api/v2/chartwebprem/sdk/v1/list_conversations", data, &out)
	return out, err
}

func (c Client) ChangeStatus(ctx context.Context, data Change) (Updated, error) {
	var out Updated
	err := c.post(ctx, "/api/v2/chartwebprem/sdk/v1/change_status", data, &out)
	return out, err
}

func (c Client) InspectGrant(ctx context.Context, data Account) (Grant, error) {
	var out Grant
	err := c.post(ctx, "/api/v2/chartwebprem/sdk/v1/inspect_grant", data, &out)
	return out, err
}
