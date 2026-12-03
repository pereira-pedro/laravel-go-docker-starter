# Laravel Go - Docker workflow.
# Requirements on the host: Docker with Compose V2, and make. Nothing else (no Go, no Node.js).
#
#   make init        first-time setup (development)
#   make dev         start the development stack
#   make help        list every target
#
# Each command selects its environment file and Compose configuration, so the development and
# production stacks never share networks, volumes or credentials.

SHELL := /bin/bash
.DEFAULT_GOAL := help

# Persist the checkout identity in the generated env files, including for direct Compose use.
CHECKOUT_ID := $(shell basename "$(CURDIR)" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9-]/-/g;s/^-*//;s/^$$/app/')-$(shell pwd -P | cksum | cut -d' ' -f1)
DEV_COMPOSE  := docker compose --env-file .env.dev -f docker-compose.dev.yml
PROD_COMPOSE := docker compose --env-file .env.prod -f docker-compose.prod.yml

HOST_UID := $(shell id -u)
HOST_GID := $(shell id -g)
# Directory name, resolved by the shell because make's own path functions split on spaces.
APP_DIR_NAME := $(shell basename "$(CURDIR)")

# `compose run` allocates a TTY; drop it when stdin is not a terminal (CI, pipes).
NOTTY = $$([ -t 0 ] || echo -T)

BACKUP_TS  := $(shell date +%Y%m%d-%H%M%S)
BACKUP_DIR ?= backups/$(BACKUP_TS)

# Free-form arguments: make dev-logs SERVICE=postgres, make prod-build PLATFORM=linux/amd64
SERVICE  ?=
PLATFORM ?=

.PHONY: help init validate \
        dev dev-build dev-down dev-logs dev-shell dev-migrate dev-debug dev-ps dev-clean test lint \
        secrets prod-build prod-push prod-release prod-pull prod-up prod-down prod-logs prod-ps prod-health \
        prod-migrate prod-deploy backup prepare-redis-restore

help: ## Show this help
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z0-9_-]+:.*## / {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

# --- Environment files -----------------------------------------------------------------

# Write the identity once. A later checkout move must keep using its existing volumes.
.env.dev .env.prod:
	@project="$${PROJECT:-$(CHECKOUT_ID)}"; \
	[[ "$$project" =~ ^[a-z0-9][a-z0-9_-]*$$ ]] || { echo "Invalid PROJECT" >&2; exit 1; }; \
	sed -e "s/^PROJECT=.*/PROJECT=$$project/" \
	    -e "s/^APP_IMAGE=laravel-go-app$$/APP_IMAGE=$$project-app/" \
	    -e 's/^SECRETS_GID=.*/SECRETS_GID=$(HOST_GID)/' \
	    $(if $(filter .env.dev,$@),-e 's/^APP_UID=.*/APP_UID=$(HOST_UID)/' -e 's/^APP_GID=.*/APP_GID=$(HOST_GID)/') \
	    "$@.example" > "$@.tmp" && mv "$@.tmp" "$@" && echo "created $@ (PROJECT=$$project)"

# --- Development -----------------------------------------------------------------------

init: .env.dev .env.prod ## First-time setup: env files, dev image, application skeleton, migrations
	@chmod +x docker/scripts/*.sh docker/supervisor/*.sh docker/redis/*.sh docker/postgres/init/*.sh
	$(DEV_COMPOSE) build
	$(DEV_COMPOSE) up -d --wait postgres redis
	$(DEV_COMPOSE) run --rm $(NOTTY) -e LARAVEL_APP_NAME="$(APP_DIR_NAME)" app bash docker/scripts/bootstrap.sh --migrate
	@echo
	@echo "Ready. Start the development stack with: make dev"

dev: .env.dev ## Start the development stack in the background (app, postgres, redis)
	@test -f go.mod || { echo "No application found. Run 'make init' first."; exit 1; }
	$(DEV_COMPOSE) up -d --build
	@echo
	@echo "Application : http://localhost:$$(. ./.env.dev; echo $${APP_PORT:-8000})"
	@echo "Vite (HMR)  : http://localhost:$$(. ./.env.dev; echo $${VITE_PORT:-5173})"
	@echo "Logs        : make dev-logs   (the first start compiles Air, give it a minute)"

dev-build: .env.dev ## Build the development image (no cache with NO_CACHE=1)
	$(DEV_COMPOSE) build $(if $(NO_CACHE),--no-cache,)

dev-down: .env.dev ## Stop the development stack (volumes are kept)
	$(DEV_COMPOSE) down

dev-logs: .env.dev ## Follow development logs (SERVICE=app|postgres|redis)
	$(DEV_COMPOSE) logs -f --tail=200 $(SERVICE)

dev-ps: .env.dev ## Show development containers and their health
	$(DEV_COMPOSE) ps

dev-shell: .env.dev ## Open a shell in the app container
	$(DEV_COMPOSE) exec app bash

dev-migrate: .env.dev ## Run the migrations in the development database
	$(DEV_COMPOSE) run --rm $(NOTTY) app bash docker/scripts/migrate.sh dev

dev-debug: .env.dev ## Run the backend under Delve (127.0.0.1:2345) without exposing the port permanently
	@set -a; . ./.env.dev; set +a; \
	echo "Delve listening on $${BIND_ADDRESS:-127.0.0.1}:$${DELVE_PORT:-2345}; the debugged server answers on port 8001"; \
	$(DEV_COMPOSE) run --rm \
	    -p "$${BIND_ADDRESS:-127.0.0.1}:$${DELVE_PORT:-2345}:2345" -p "$${BIND_ADDRESS:-127.0.0.1}:8001:8000" \
	    app dlv debug --headless --listen=0.0.0.0:2345 --api-version=2 --accept-multiclient --continue .

dev-clean: .env.dev ## DESTRUCTIVE: stop the dev stack and delete its volumes (database, redis, caches)
	@read -r -p "This deletes ALL development volumes, including the database. Continue? [y/N] " answer; \
	[ "$$answer" = "y" ] || { echo "aborted"; exit 1; }
	$(DEV_COMPOSE) down -v --remove-orphans

test: .env.dev ## Run go test ./... (the framework uses laravel_test_N databases, never the dev one)
	$(DEV_COMPOSE) run --rm $(NOTTY) app go test -count=1 ./...

lint: .env.dev ## gofmt check, go vet, frontend type check and lint
	$(DEV_COMPOSE) run --rm $(NOTTY) app bash -c '\
	  unformatted="$$(find . -name "*.go" -not -path "./node_modules/*" -print0 | xargs -0 gofmt -l)"; \
	  if [ -n "$$unformatted" ]; then echo "gofmt needed on:"; echo "$$unformatted"; exit 1; fi; \
	  go vet ./... && npm run types:check && npm run check'

validate: .env.dev .env.prod ## Validate both compose files
	$(DEV_COMPOSE) config --quiet && echo "docker-compose.dev.yml: OK"
	APP_URL=https://validate.example.test $(PROD_COMPOSE) config --quiet && echo "docker-compose.prod.yml: OK"

# --- Production ------------------------------------------------------------------------

# Compose resolves PROJECT from the environment or the persisted checkout configuration.
prod_project = $$($(PROD_COMPOSE) config --environment | sed -n 's/^COMPOSE_PROJECT_NAME=//p')

secrets: .env.prod ## Generate credentials outside the checkout, keeping existing keys
	@docker/scripts/generate-secrets.sh "$(prod_project)"

prepare-redis-restore: .env.prod ## Verify RDB in a fresh volume (RDB=/path/to/redis.rdb)
	@docker/scripts/prepare-redis-restore.sh "$$RDB" "$$($(PROD_COMPOSE) config --images redis)" "$(prod_project)"

define check_prod
	@docker/scripts/generate-secrets.sh "$(prod_project)" --check
	@if grep -qE '^APP_URL=.*example\.com' .env.prod && [ -z "$$APP_URL" ]; then \
	  echo "Set APP_URL in .env.prod to the public URL of the application."; exit 1; fi
endef

prod-build: .env.prod ## Build the production image (APP_VERSION from .env.prod; PLATFORM=linux/amd64|linux/arm64)
	BUILD_DATE="$$(date -u +%Y-%m-%dT%H:%M:%SZ)" APP_REVISION="$${APP_REVISION:-$$(git rev-parse --short HEAD 2>/dev/null || echo unknown)}" \
	$(if $(PLATFORM),DOCKER_DEFAULT_PLATFORM=$(PLATFORM),) $(PROD_COMPOSE) build $(if $(PULL),--pull,) app

prod-push: .env.prod ## Push the production image to its registry (set APP_IMAGE in .env.prod)
	$(PROD_COMPOSE) push app

# Value of a variable the way Compose resolves it: the environment wins, then .env.prod.
define prod_var
$$(v="$${$(1):-}"; [ -n "$$v" ] || v="$$(grep -E '^$(1)=' .env.prod | tail -n 1 | cut -d= -f2-)"; printf '%s' "$$v")
endef

prod-release: .env.prod ## Build a multi-arch image (amd64 + arm64) and push it to the registry in APP_IMAGE
	@image="$(call prod_var,APP_IMAGE)"; image="$${image:-laravel-go-app}:$(call prod_var,APP_VERSION)"; \
	uid="$(call prod_var,APP_UID)"; gid="$(call prod_var,APP_GID)"; \
	echo "Building and pushing $$image (linux/amd64, linux/arm64)"; \
	docker buildx build --platform linux/amd64,linux/arm64 --target production \
	  --build-arg APP_UID="$${uid:-10001}" --build-arg APP_GID="$${gid:-10001}" \
	  --build-arg VERSION="$(call prod_var,APP_VERSION)" \
	  --build-arg REVISION="$${APP_REVISION:-$$(git rev-parse --short HEAD 2>/dev/null || echo unknown)}" \
	  --build-arg BUILD_DATE="$$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
	  --tag "$$image" --push .

prod-pull: .env.prod ## Pull the production image from its registry
	$(PROD_COMPOSE) pull app

prod-up: .env.prod ## Start the production stack (existing image only; run migrations first on upgrades)
	$(check_prod)
	$(PROD_COMPOSE) up -d --no-build --wait

prod-down: .env.prod ## Stop the production stack. Volumes are NEVER removed
	$(PROD_COMPOSE) down

prod-logs: .env.prod ## Follow production logs (SERVICE=app|postgres|redis)
	$(PROD_COMPOSE) logs -f --tail=200 $(SERVICE)

prod-ps: .env.prod ## Show production containers and their health
	$(PROD_COMPOSE) ps

prod-health: .env.prod ## Check liveness and readiness of the production app
	$(PROD_COMPOSE) exec -T app /usr/local/lib/laravel-go/healthcheck.sh live && echo "live: OK"
	$(PROD_COMPOSE) exec -T app /usr/local/lib/laravel-go/healthcheck.sh ready && echo "ready: OK"

prod-migrate: .env.prod ## Run ./app migrate --force in a one-off container (explicit deployment step)
	$(check_prod)
	$(PROD_COMPOSE) run --rm $(NOTTY) app /usr/local/lib/laravel-go/migrate.sh prod

prod-deploy: .env.prod ## Deploy: start databases, run migrations, then roll out the new app version
	$(check_prod)
	$(PROD_COMPOSE) up -d --no-build --wait postgres redis
	$(PROD_COMPOSE) run --rm $(NOTTY) app /usr/local/lib/laravel-go/migrate.sh prod
	$(PROD_COMPOSE) up -d --no-build --wait app

backup: .env.prod ## Back up PostgreSQL, Redis and the app storage into ./backups/<timestamp>
	$(check_prod)
	@mkdir -p "$(BACKUP_DIR)" && chmod 700 "$(BACKUP_DIR)"
	$(PROD_COMPOSE) exec -T postgres sh -c 'pg_dump -U "$$POSTGRES_USER" -d "$$APP_DB_NAME" --format=custom' > "$(BACKUP_DIR)/postgres.dump"
	$(PROD_COMPOSE) exec -T redis sh -c 'REDISCLI_AUTH="$$(cat /run/secrets/redis_password)" redis-cli --no-auth-warning --rdb /tmp/backup.rdb > /dev/null && cat /tmp/backup.rdb && rm -f /tmp/backup.rdb' > "$(BACKUP_DIR)/redis.rdb"
	$(PROD_COMPOSE) exec -T app tar -C /app -czf - storage > "$(BACKUP_DIR)/storage.tar.gz"
	@chmod 600 "$(BACKUP_DIR)"/*
	@echo "Backup written to $(BACKUP_DIR). APP_KEY is NOT included: back up the external app_key separately and securely."
