package bootstrap

import (
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"go.laravel.com/config"
)

func writeFile(t *testing.T, content string) string {
	t.Helper()

	path := filepath.Join(t.TempDir(), "credential")
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}

	return path
}

func passwordOf(t *testing.T, rawURL string) string {
	t.Helper()

	parsed, err := url.Parse(rawURL)
	if err != nil {
		t.Fatal(err)
	}
	password, _ := parsed.User.Password()

	return password
}

func TestConfigureReadsCredentialsFromFiles(t *testing.T) {
	env := config.NewEnv(map[string]string{
		"APP_KEY_FILE":           writeFile(t, "base64:abc123\n"),
		"DATABASE_URL":           "postgres://laravel@postgres:5432/laravel?sslmode=disable",
		"DATABASE_PASSWORD_FILE": writeFile(t, "p@ss:w/rd#1"),
		"REDIS_URL":              "redis://redis:6379",
		"REDIS_PASSWORD_FILE":    writeFile(t, "r3d!s&co"),
	})
	cfg := config.FromEnv(env)

	configure(cfg, env)

	if err := env.Err(); err != nil {
		t.Fatal(err)
	}
	if cfg.App.Key != "base64:abc123" {
		t.Fatalf("App.Key = %q", cfg.App.Key)
	}

	database, err := url.Parse(cfg.Database.URL)
	if err != nil {
		t.Fatal(err)
	}
	if database.User.Username() != "laravel" || database.Host != "postgres:5432" || database.Query().Get("sslmode") != "disable" {
		t.Fatalf("Database.URL lost its user, host or options: %s", database.Redacted())
	}
	if got := passwordOf(t, cfg.Database.URL); got != "p@ss:w/rd#1" {
		t.Fatalf("database password = %q, want the file's contents", got)
	}

	for _, name := range []string{"default", "cache"} {
		if got := passwordOf(t, cfg.Redis.Connections[name].URL); got != "r3d!s&co" {
			t.Fatalf("Redis connection %q password = %q, want the file's contents", name, got)
		}
	}
}

func TestConfigureKeepsTheEnvironmentWithoutCredentialFiles(t *testing.T) {
	env := config.NewEnv(map[string]string{
		"APP_KEY":      "base64:from-env",
		"DATABASE_URL": "postgres://laravel:password@postgres/laravel",
		"REDIS_URL":    "redis://redis:6379",
	})
	cfg := config.FromEnv(env)

	configure(cfg, env)

	if cfg.App.Key != "base64:from-env" || cfg.Database.URL != "postgres://laravel:password@postgres/laravel" || cfg.Redis.Connections["default"].URL != "redis://redis:6379" {
		t.Fatalf("configure changed settings that had no credential file: %+v", cfg.Database)
	}
	if err := env.Err(); err != nil {
		t.Fatal(err)
	}
}

func TestConfigureReportsAMissingCredentialFile(t *testing.T) {
	env := config.NewEnv(map[string]string{
		"APP_KEY_FILE": filepath.Join(t.TempDir(), "missing"),
		"DATABASE_URL": "postgres://laravel@postgres/laravel",
	})
	cfg := config.FromEnv(env)

	configure(cfg, env)

	if env.Err() == nil {
		t.Fatal("env.Err() is nil, want the startup to refuse a missing APP_KEY_FILE")
	}
}

func TestAPasswordFileNeedsAConnectionURL(t *testing.T) {
	env := config.NewEnv(map[string]string{"DATABASE_PASSWORD_FILE": writeFile(t, "secret")})
	cfg := config.FromEnv(env)

	configure(cfg, env)

	if env.Err() == nil {
		t.Fatal("env.Err() is nil, want an error because DATABASE_URL is not set")
	}
}

func TestTrustedProxies(t *testing.T) {
	t.Setenv("TRUSTED_PROXIES", " 10.0.0.0/8, 172.29.250.0/24 ,,")

	want := []string{"10.0.0.0/8", "172.29.250.0/24"}
	if got := trustedProxies(); !slices.Equal(got, want) {
		t.Fatalf("trustedProxies() = %v, want %v", got, want)
	}
}

func TestNoProxyIsTrustedByDefault(t *testing.T) {
	t.Setenv("TRUSTED_PROXIES", "")

	if got := trustedProxies(); len(got) != 0 {
		t.Fatalf("trustedProxies() = %v, want none", got)
	}
}
