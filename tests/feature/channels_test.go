package feature_test

import (
	"crypto/rand"
	"testing"

	"go.laravel.com/laraveltest"

	"app/database/factories"
	"app/tests"
)

func TestOnlySignedInUsersCanSubscribeToTheExampleChannel(t *testing.T) {
	client := tests.New(t, laraveltest.Env(map[string]string{
		"BROADCAST_CONNECTION": "reverb",
		"REVERB_APP_ID":        "test",
		"REVERB_APP_KEY":       rand.Text(),
		"REVERB_APP_SECRET":    rand.Text(),
	}))
	subscription := map[string]string{
		"channel_name": "private-example-channel",
		"socket_id":    "123.456",
	}

	client.PostJSON("/broadcasting/auth", subscription).AssertForbidden()

	user := client.Create(factories.User)
	client.ActingAs(&user).PostJSON("/broadcasting/auth", subscription).AssertOK()
}
