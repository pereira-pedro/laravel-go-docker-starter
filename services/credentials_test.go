package services_test

import (
	"os"
	"path/filepath"
	"testing"

	"go.laravel.com/config"

	"app/services"
)

func writeCredential(t *testing.T, content string) string {
	t.Helper()

	path := filepath.Join(t.TempDir(), "credential")
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}

	return path
}

func TestACredentialIsReadFromItsFile(t *testing.T) {
	env := config.NewEnv(map[string]string{
		"STRIPE_KEY":      "from-the-environment",
		"STRIPE_KEY_FILE": writeCredential(t, "sk_live_123\n"),
	})

	if got := services.Credential(env, "STRIPE_KEY"); got != "sk_live_123" {
		t.Fatalf("Credential() = %q, want the file's contents without the trailing newline", got)
	}
	if err := env.Err(); err != nil {
		t.Fatal(err)
	}
}

func TestACredentialFallsBackToTheVariable(t *testing.T) {
	env := config.NewEnv(map[string]string{"STRIPE_KEY": "from-the-environment"})

	if got := services.Credential(env, "STRIPE_KEY"); got != "from-the-environment" {
		t.Fatalf("Credential() = %q, want the variable's value", got)
	}
}

func TestAnUnusableCredentialFileIsReported(t *testing.T) {
	paths := map[string]string{
		"missing": filepath.Join(t.TempDir(), "missing"),
		"empty":   writeCredential(t, "\n"),
	}

	for name, path := range paths {
		t.Run(name, func(t *testing.T) {
			env := config.NewEnv(map[string]string{"STRIPE_KEY_FILE": path})

			if got := services.Credential(env, "STRIPE_KEY"); got != "" {
				t.Fatalf("Credential() = %q, want an empty value", got)
			}
			if env.Err() == nil {
				t.Fatal("env.Err() is nil, want the startup to report the unusable file")
			}
		})
	}
}
