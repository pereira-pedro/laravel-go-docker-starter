package bootstrap

import (
	"errors"
	"net/url"
	"os"
	"strings"

	"go.laravel.com/config"

	"app/services"
)

// configure reads the credentials that Docker secrets mount as files, so they never enter the
// process environment: APP_KEY_FILE, DATABASE_PASSWORD_FILE and REDIS_PASSWORD_FILE. Without
// those variables the settings from the environment, such as in development, are used as is.
func configure(cfg *config.Config, env *config.Env) {
	cfg.App.Key = services.Credential(env, "APP_KEY")
	cfg.Database.URL = withPasswordFile(env, "DATABASE_PASSWORD_FILE", cfg.Database.URL)

	for name, connection := range cfg.Redis.Connections {
		connection.URL = withPasswordFile(env, "REDIS_PASSWORD_FILE", connection.URL)
		cfg.Redis.Connections[name] = connection
	}
}

// withPasswordFile returns rawURL carrying the password stored in the file that the variable
// name points to, or rawURL unchanged when the variable is not set.
func withPasswordFile(env *config.Env, name, rawURL string) string {
	return env.Value(name, rawURL, func(path string) (string, error) {
		password, err := services.ReadCredentialFile(path)
		if err != nil {
			return "", err
		}

		return withPassword(rawURL, password)
	})
}

// withPassword sets the password of rawURL, percent-encoding every character that is special
// in a URL. The error never includes rawURL, which may hold credentials.
func withPassword(rawURL, password string) (string, error) {
	parsed, err := url.Parse(rawURL)
	if rawURL == "" || err != nil {
		return "", errors.New("needs a valid connection URL to add the password to")
	}

	var username string
	if parsed.User != nil {
		username = parsed.User.Username()
	}
	parsed.User = url.UserPassword(username, password)

	return parsed.String(), nil
}

// trustedProxies lists the addresses and networks in TRUSTED_PROXIES (comma separated) whose
// X-Forwarded-* headers Laravel trusts. Nothing is trusted unless the variable is set.
func trustedProxies() []string {
	var proxies []string
	for proxy := range strings.SplitSeq(os.Getenv("TRUSTED_PROXIES"), ",") {
		if proxy = strings.TrimSpace(proxy); proxy != "" {
			proxies = append(proxies, proxy)
		}
	}

	return proxies
}
