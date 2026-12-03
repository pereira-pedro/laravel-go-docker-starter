package services

import (
	"errors"
	"io/fs"
	"os"
	"strings"

	"go.laravel.com/config"
)

// Credential returns the value of the variable name. When NAME_FILE is set, the value is read
// from that file instead, such as a Docker secret mounted under /run/secrets, so the credential
// never has to live in an environment variable. A file that is missing or empty stops the
// application at startup, like any other invalid variable.
func Credential(env *config.Env, name string) string {
	return env.Value(name+"_FILE", env.String(name, ""), ReadCredentialFile)
}

// ReadCredentialFile returns the contents of a credential file without its trailing newline.
// The errors complete the sentence `NAME_FILE is set to "path", which ...` and never include
// the credential itself.
func ReadCredentialFile(path string) (string, error) {
	content, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return "", errors.New("doesn't exist")
	}
	if err != nil {
		return "", errors.New("isn't readable by the application")
	}

	credential := strings.TrimRight(string(content), "\r\n")
	if credential == "" {
		return "", errors.New("is empty")
	}

	return credential, nil
}
