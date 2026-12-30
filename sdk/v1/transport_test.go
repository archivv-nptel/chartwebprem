package chartwebprem

import (
	"context"
	"testing"
)

func TestSecureOrigin(t *testing.T) {
	for _, origin := range []string{"http://example.org", "https://user@example.org", "https://example.org/?token", "https://example.org/path"} {
		client := Client{Origin: origin, Key: "unused"}
		if _, err := client.ListConversations(context.Background(), Page{AccountId: 1, Limit: 1}); err == nil || err.Error() != "expected secure origin" {
			t.Errorf("invalid origin accepted: %s", origin)
		}
	}
}
