# Laravel Go Docker stack for development and production

Run a [Laravel Go](https://laravel.com/go/docs/installation) application (beta) on AMD64 or ARM64 with separate Docker Compose projects for development and production. The host needs Docker and GNU Make. Go, Node.js, and the Laravel CLI run inside the containers.

## Your first local app

The checkout includes a working Go application. Start Docker, then open a terminal in the directory containing the `Makefile`. On Windows, use a WSL Linux shell with Docker integration enabled. Run these commands on your computer:

```sh
docker info             # A Server section means the Docker engine is reachable
docker compose version
make --version          # GNU Make 3.81 or later
make init               # First setup: install dependencies, create the app key, and migrate the database
make dev                # Start the app and print its URL
```

Open the **Application** URL printed by `make dev` (default [http://localhost:8000](http://localhost:8000)). The welcome page shows the Laravel Go version and a Documentation link. The Vite URL serves frontend assets. Visit [http://localhost:8000/api/version](http://localhost:8000/api/version) to see the framework version returned by Go as JSON. If you changed `APP_PORT`, use that port for both URLs.

The first build downloads and compiles dependencies. If the browser cannot connect yet, run `make dev-ps` to see the service status and `make dev-logs SERVICE=app` to follow startup. Press Ctrl+C to leave the logs. If Docker reports a port conflict, change the affected [port in `.env.dev`](#ports) and rerun `make dev`.

### Add your first Go endpoint

1. Open [routes/api.go](routes/api.go) in your editor on the host. Inside the existing `API` function, add this line below the `/version` route:

   ```go
   route.Get("/hello", hello)
   ```

2. In the same file, add the handler below the existing `version` function. The file already imports `web`.

   ```go
   func hello(*web.Request) *web.Response {
       return web.JSON(map[string]string{"message": "Hello from Go!"})
   }
   ```

3. Save the file. Air rebuilds the Go server automatically. Open [http://localhost:8000/api/hello](http://localhost:8000/api/hello). You should see `{"message":"Hello from Go!"}`. Laravel adds the `/api` prefix when it registers these routes, so the route declaration uses just `/hello`.

To see how a browser page works, follow the `/` route from [routes/web.go](routes/web.go) to [the Go handler](handlers/welcome/welcome.go). The handler passes the framework version to [the React welcome page](resources/js/pages/Welcome.tsx) through Inertia. For an example of testing an API response, see [the version endpoint test](tests/feature/api_test.go).

Run `make test` from the host to check the application. When you finish, `make dev-down` stops the containers and keeps your data. Next time, run `make dev` to resume.

## Reference

- [Architecture](#architecture)
- [Component versions](#component-versions)
- [Prerequisites](#prerequisites)
- [Project setup](#project-setup)
- [Development](#development)
- [Credentials](#credentials)
- [Production](#production)
- [Migrations](#migrations)
- [Queue workers](#queue-workers)
- [Persistence](#persistence)
- [Backup and restore](#backup-and-restore)
- [Updating dependencies](#updating-dependencies)
- [Troubleshooting](#troubleshooting)
- [Known beta limitations](#known-beta-limitations)
- [Repository layout](#repository-layout)

## Architecture

Each environment defines three services in its own self-contained Compose file.

| Service | Development (`docker-compose.dev.yml`) | Production (`docker-compose.prod.yml`) |
|---|---|---|
| `app` | Ubuntu 26.04, Go, Node.js, Laravel CLI, and Delve. Runs `laravel dev`. | Ubuntu 26.04 runtime. Supervisor runs `./app` and `./app queue:work`. |
| `postgres` | Official image pinned by tag and digest. No published port. | Same image, with a non-root user and a read-only root filesystem. |
| `redis` | Official image pinned by tag and digest. No published port. | Same image, with a password supplied through a Docker secret, AOF persistence, and `noeviction`. |

```text
Development
  Host (127.0.0.1) ── app :8000, Vite :5173, Delve :2345 (on demand)
                       │
                   edge network ── app ── backend network ── postgres, redis

Production
  Reverse proxy ── 127.0.0.1:8000
                       │
                   edge network ── app ── internal backend network ── postgres, redis
                   (outbound access)      (no internet access or published ports)
```

When creating environment files, the Makefile writes a `PROJECT` identifier derived from the checkout name and path. Compose uses `<PROJECT>-dev` and `<PROJECT>-prod` to isolate containers, networks, and volumes. Keep this value when moving an installation. Older environment files without `PROJECT` still use `laravel-go` and its existing volumes. If you previously used `make PROJECT=my-app`, set `PROJECT=my-app` in the corresponding environment files. Allocate distinct host ports and subnets when running several installations on the same host. Compose manages container names and addresses. Docker DNS resolves `postgres:5432` and `redis:6379`.

### Dockerfile stages

| Stage | Contents |
|---|---|
| `base` | Ubuntu 26.04, TLS certificates, `curl`, `tzdata`, and a non-root user with configurable UID/GID. |
| `toolchain` | Base image plus compilers, Git, Go, and Node.js. The build verifies SHA-256 checksums for both toolchains. |
| `development` | Toolchain plus Laravel CLI, Delve, and diagnostic tools including `psql`, `redis-cli`, `ping`, `dig`, `ss`, and `jq`. |
| `builder` | Runs `go mod download`, `npm ci`, `npm run build`, and `go build -trimpath` with BuildKit cache mounts. |
| `production` | Base image plus Supervisor, the compiled binary, `public/`, and `storage/`. Source code and development tools stay in the build stages. |

The framework and its default dependencies (pgx and go-redis) are pure Go, so the build uses `CGO_ENABLED=0`. If a dependency requires cgo, pass `--build-arg CGO_ENABLED=1`. The builder includes a C toolchain and the runtime image includes libc.

## Component versions

| Component | Version | Notes |
|---|---|---|
| Base image | `ubuntu:26.04` (26.04.1 LTS) | Dockerfile base stage. |
| Go | 1.27.4 | Official archive with an architecture-specific SHA-256 checksum (`TARGETARCH`). Uses `GOTOOLCHAIN=local`. |
| Node.js | 26.14.0 (Lithium LTS) | Matches the `engines` range in `package.json`. The build verifies the archive checksum and runs `npm ci` with `engine-strict`. |
| Laravel CLI | 0.5.5 | The build verifies the versioned installer's SHA-256 checksum before installing under `$HOME/.laravel/bin`. |
| Delve | v1.27.2 | Development debugger. |
| Laravel Go | `go.laravel.com v0.5.0` | Beta. See [known limitations](#known-beta-limitations). |
| Vite Plus / Air | 1.8.0 / v1.67.4 | Defined in the generated `package.json`. |
| PostgreSQL | 18.7 (Debian trixie) | Both environments use the same major version, pinned by tag and digest. |
| Redis | 8.8.4 (Alpine 3.23) | Pinned by tag and digest. |
| Supervisor | 4.3.0 (Ubuntu package) | Production only. |
| Tested with | Docker 29.10, Compose 5.8, Buildx 0.39 | |

The stack uses PostgreSQL 18 for its longer patch history compared with 19. The Debian image uses glibc. Switching an existing database to Alpine's musl can change index collation and invalidate index ordering.

> **PostgreSQL 18+ data directory.** The image sets `PGDATA=/var/lib/postgresql/18/docker` and declares `/var/lib/postgresql` as its volume. Mount the named volume there. Images through version 17 used `/var/lib/postgresql/data`.

## Prerequisites

- Docker Engine or Docker Desktop with Compose V2 or later and BuildKit enabled.
- GNU Make 3.81 or later. The version supplied with macOS works.
- Internet access on first use to fetch images, Go modules, and npm packages.

The host scripts use standard command-line utilities such as `od`, `head`, `base64`, and `tr`.

## Project setup

```bash
make init   # Create the environment files, build the image, start the databases, and run migrations
make dev    # Start the development stack
```

You can repeat `make init`. Inside the development container, `docker/scripts/bootstrap.sh` performs these steps:

1. Checks for an existing application using `go.mod`, `main.go`, and `bootstrap/app.go`.
2. If the application is missing, runs `laravel new <name> --go` in a temporary directory. It merges missing entries into `.gitignore` and `.env.example` and keeps existing files, including the README and Docker configuration.
3. Installs the Go and frontend dependencies using `go.sum` and `package-lock.json`. It runs `npm ci` on first setup and when the lockfile changes.
4. Creates `.env` from `.env.example` with mode `0600` and generates `APP_KEY` only if it is missing.
5. Warms the Air build cache for the tools that `laravel dev` downloads and compiles on first use.
6. Waits for PostgreSQL and Redis and runs migrations when invoked with `--migrate`.
7. Sets the permissions needed by the application.

Restarting a container reuses the existing application. The generated frontend uses Inertia, React, TypeScript, Tailwind CSS, and Vite Plus.

## Development

```bash
make dev          # http://localhost:8000
make dev-logs     # Follow logs (SERVICE=app|postgres|redis)
make dev-shell    # Open a shell in the app container
make dev-migrate  # Run laravel migrate
make test         # Run go test -count=1 ./...
make lint         # Run gofmt checks, go vet, tsc, and vp check
make dev-down     # Stop the stack and keep its volumes
make dev-build    # Rebuild the image (set NO_CACHE=1 for a clean build)
make dev-clean    # Delete development volumes as well (requires confirmation)
```

Run `make help` to list all targets. The main command, `laravel dev`, starts one HTTP server, one queue worker, and the Vite server. A second worker would compete with the first for jobs.

### Hot reload and HMR

- **Go backend.** Air rebuilds and restarts the server and worker when a `.go` file, `go.mod`, `go.sum`, or `.env` changes. File events worked with Docker Desktop and VirtioFS without polling.
- **Frontend.** Vite Plus listens on `VITE_HOST=0.0.0.0` and uses `VITE_PORT` inside the container and on the host. Docker enables `strictPort`. The HMR WebSocket and `public/hot` use `VITE_HMR_HOST=localhost` so the browser can reach the published port.
- **Optional polling.** If the container misses host file changes, set `VITE_USE_POLLING=true` and optionally `VITE_POLLING_INTERVAL` in `.env.dev`. Run `make dev` to recreate the container. Polling is off by default to save CPU.

`vite.config.ts` reads these variables. Outside Docker, Vite uses its usual defaults when the variables are unset.

### Ports

Configure published ports in `.env.dev`. By default they bind only to `127.0.0.1` (`BIND_ADDRESS`).

| Service | Variable | Default | Notes |
|---|---|---|---|
| Application | `APP_PORT` | 8000 | `APP_URL` follows this port. |
| Vite/HMR | `VITE_PORT` | 5173 | Same port inside the container and on the host. |
| Delve | `DELVE_PORT` | 2345 | Published only while `make dev-debug` runs. |

In both environments, the app reaches `postgres:5432` and `redis:6379` over the `backend` network. Neither service publishes a host port. For maintenance, run `make dev-shell` to use `psql` or `redis-cli`, or run the clients directly:

```bash
docker compose --env-file .env.dev -f docker-compose.dev.yml exec postgres psql -U postgres
docker compose --env-file .env.dev -f docker-compose.dev.yml exec redis redis-cli
```

If Docker reports `port is already allocated`, change the affected `APP_PORT` or `VITE_PORT` in `.env.dev`. For example, these settings serve the app at `http://localhost:8081` and Vite on port `5174`:

```dotenv
APP_PORT=8081
VITE_PORT=5174
```

`APP_URL=http://localhost:${APP_PORT}` follows the published application port. `SERVER_PORT` controls the Go listener inside the development container (default `8000`). In production, set `APP_PORT` in `.env.prod`. Vite runs only in development. Run `make dev` after changing development port mappings.

### Permissions and UID/GID

The application runs as the non-root `app` user. `make init` writes your `id -u` and `id -g` to `APP_UID` and `APP_GID` in `.env.dev` so you own files created in the source bind mount. Run `make dev-build` after changing either value.

Named volumes hold `storage/` (`app-storage`), Go modules (`go-mod`), the Go build cache (`go-build`), `node_modules`, and the npm cache. Keeping dependencies in Docker prevents the host and container from mixing native binaries, for example on ARM64 macOS and Linux.

The `app-storage` mount at `/app/storage` hides the host checkout's `storage/` directory inside the container. Existing files stay on the host. Migrate any files you need into the volume when switching an existing installation, and run `make dev` to rebuild the image and recreate the containers.

### Debugging with Delve

```bash
make dev-debug
```

This starts a temporary container with `dlv debug --headless` on `127.0.0.1:2345`. The debugged server listens at `http://127.0.0.1:8001`. Delve connections are unauthenticated and unencrypted, so keep `BIND_ADDRESS=127.0.0.1`. The debugger port is published only for this session.

To attach VS Code, use the following `.vscode/launch.json` configuration:

```json
{
  "version": "0.2.0",
  "configurations": [
    {
      "name": "Laravel Go (Docker)",
      "type": "go",
      "request": "attach",
      "mode": "remote",
      "host": "127.0.0.1",
      "port": 2345,
      "substitutePath": [{ "from": "${workspaceFolder}", "to": "/app" }]
    }
  ]
}
```

### Tests

Each test package uses a numbered database such as `laravel_test_1` or `laravel_test_2` alongside the application database selected by `DATABASE_URL`. The development role therefore has `CREATEDB` and access to the `postgres` maintenance database. The production role has no `CREATEDB` privilege. Tests use in-memory cache, sessions, and queues as configured in `tests/tests.go`.

## Credentials

### Development settings

| File | Purpose |
|---|---|
| `.env.dev` | Container settings including ports, UID/GID, database accounts, drivers, and Vite. Compose reads this file and passes it to the app container. These values take precedence over `.env`. |
| `.env` | Application settings such as `APP_NAME`, `MAIL_*`, and `APP_KEY`. Created from `.env.example`. |

Define each variable in one file. The default development credentials (`laravel`/`password`) are for local use only.

### Production secrets

```bash
make secrets    # Generate the four production credentials outside the checkout
```

`docker/scripts/generate-secrets.sh` keeps existing secrets. It reads random bytes from `/dev/urandom` and writes the passwords as 24-byte hex strings and the application key as `base64:` followed by 32 Base64-encoded random bytes. It creates files with mode `0640` and prints only their names and location.

The destination is `$HOME/.config/laravel-go/<production-compose-project>/secrets/`. Generate secrets and start Compose under the same host account. When upgrading an older installation, move the four existing files from `./secrets/` to this directory (mode `0700`), preserving their contents, group, and permissions. The generator stops if it finds credentials in the old location. Recreate the development container to apply the mount that hides the legacy directory.

Compose mounts the following files under `/run/secrets/`:

| Secret | Consumers |
|---|---|
| `app_key` | Application |
| `postgres_password` | Application and PostgreSQL, which creates the application role |
| `postgres_admin_password` | PostgreSQL, via `POSTGRES_PASSWORD_FILE` for the admin account |
| `redis_password` | Application and Redis |

The application's `Configure` hook implements `*_FILE` handling in `bootstrap/runtime.go` and `services/credentials.go`:

- `APP_KEY_FILE` supplies `APP_KEY`.
- `DATABASE_PASSWORD_FILE` supplies the password for `DATABASE_URL`.
- `REDIS_PASSWORD_FILE` supplies the password for `REDIS_URL`.

Go's `net/url` escapes special characters in passwords. A missing, unreadable, or empty file stops startup. The error identifies the variable and path and omits the secret value. The production entrypoint (`docker/scripts/entrypoint.prod.sh`) also checks `*_FILE` variables that point into `/run/secrets/` and exits with status 78 on failure.

For an additional credential, such as an external API key, declare a Compose secret and set `NAME_FILE=/run/secrets/name`. Read it in `services.New` with `services.Credential(env, "NAME")`. This reads the file when `NAME_FILE` is set and falls back to `NAME` otherwise.

Reading credentials directly in the Go application keeps their values out of the image layers, build arguments, container configuration, and environment inherited by child processes. Exporting them in a shell entrypoint would expose them through places such as `/proc/<pid>/environ` and diagnostic dumps.

> **Standalone Compose secrets** are bind-mounted host files. Protect the host, the external secrets directory, and backups. Standalone Compose does not provide Swarm's encrypted secret store. The bind mount preserves host permissions. `make .env.prod` sets `SECRETS_GID` to your host group ID, and `group_add` grants the containers access to the group-readable files.

## Production

### First installation

```bash
make .env.prod            # Create .env.prod if missing
$EDITOR .env.prod         # Set APP_URL, APP_VERSION, EDGE_SUBNET, and resource limits
make secrets              # Generate credentials and back up app_key separately
make prod-build           # Build the image, or use make prod-pull for a registry image
make prod-deploy          # Start the databases, run migrations, and start the app
```

Set `APP_URL` to the public address. In production, Laravel accepts requests for that host and its subdomains and returns HTTP 400 for other hosts. The framework handles `/up` before host validation. Set `APP_VERSION` to an immutable tag such as `0.5.0` or `1.4.2`. Compose requires an explicit version. Keep secret values outside `.env.prod`.

Compose sets `APP_ENV=production`, `APP_DEBUG=false`, `SERVER_HOST=0.0.0.0`, `SERVER_PORT=8000`, `LOG_CHANNEL=stderr`, `LOG_LEVEL=info`, `INERTIA_SSR=false`, `CACHE_STORE=redis`, `SESSION_DRIVER=redis`, `QUEUE_CONNECTION=redis`, `REDIS_DB=0`, and `REDIS_CACHE_DB=1`. The Go binary serves HTTP directly.

### Versioned images and registries

```bash
# On the build machine or in CI
make prod-release     # Build for amd64 and arm64 and push $APP_IMAGE:$APP_VERSION
# For a single architecture
make prod-build prod-push

# On the server
make prod-pull prod-deploy
```

Set `APP_IMAGE` (for example, `ghcr.io/your-org/support-desk`) and `APP_VERSION` in `.env.prod`. To select a local build architecture, run `make prod-build PLATFORM=linux/amd64`.

### Upgrading

1. Change `APP_VERSION` and build or pull the new image.
2. Run `make prod-deploy`. Migrations finish before the new version receives traffic. The previous container continues serving during migrations, so the new schema must be compatible with the previous version. See [Rollback](#rollback).

`make prod-up` starts the stack with the existing image. It skips builds and migrations. `make prod-down` stops the stack and keeps its volumes.

### Reverse proxy

The application publishes `127.0.0.1:${APP_PORT}` (default `8000` on both the host and the container). If you change `APP_PORT`, update the upstream port in your host proxy. Terminate TLS in a reverse proxy on the host or in a container on `<PROJECT>-prod_edge`.

Laravel Go accepts `X-Forwarded-*` headers only from peers in `TRUSTED_PROXIES`. By default this is the fixed `EDGE_SUBNET`. Forwarded HTTPS from a trusted peer marks the session cookie as `Secure`. The same header from an untrusted peer is ignored. Avoid `TRUSTED_PROXIES=*` unless the proxy overwrites the client-supplied forwarding headers.

**Caddy**

```caddyfile
app.example.com {
    reverse_proxy 127.0.0.1:8000
}
```

**Nginx**

```nginx
server {
    listen 443 ssl;
    server_name app.example.com;
    # ssl_certificate / ssl_certificate_key ...

    location / {
        proxy_pass http://127.0.0.1:8000;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $remote_addr;   # Overwrite the client-supplied header
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

**HAProxy**

```haproxy
frontend https
    bind :443 ssl crt /etc/haproxy/certs/app.pem
    http-request set-header X-Forwarded-Proto https
    http-request set-header X-Forwarded-For %[src]
    default_backend app

backend app
    option httpchk GET /up
    server app 127.0.0.1:8000 check
```

**Traefik.** Attach its container to `<PROJECT>-prod_edge` and point the service at `http://app:8000`. Its address falls within the trusted `EDGE_SUBNET`. If Compose reports `Pool overlaps with other one on this address space`, select an unused `/24` subnet in `.env.prod`.

### Health checks

| Check | What passes | Used by |
|---|---|---|
| Liveness (`live`) | `GET /up` returns HTTP 200. The framework responds before middleware and does not query either database. | Monitors and proxies that need to distinguish a running HTTP server from a dependency outage. |
| Readiness (`ready`) | The liveness check passes, PostgreSQL responds to its protocol, and Redis accepts authentication and responds to `PING`. | Compose health checks, `up --wait`, and proxies that use Docker health status. |

`make prod-health` runs both application checks from `docker/scripts/healthcheck.sh`. The script works without installing database clients in the app image or passing the Redis password on the command line. The database containers run their own checks with `pg_isready` and `redis-cli ping`. Redis reads its password through `REDISCLI_AUTH` from the mounted secret.

During a dependency outage, readiness marks the app `unhealthy`. Docker leaves it running, and it can recover when PostgreSQL or Redis returns.

### Security

The production configuration applies the following settings:

- The app runs as UID `10001` by default. PostgreSQL and Redis run as their service users. All three use `no-new-privileges`.
- Containers drop all Linux capabilities (`cap_drop: ALL`) and use neither privileged mode, host networking, nor the Docker socket.
- Root filesystems are read-only. Writable locations include `/tmp`, `/run/postgresql`, the application storage volume, and the database volumes.
- `APP_CPUS`, `APP_MEMORY`, `POSTGRES_*`, and `REDIS_*` control CPU and memory limits.
- Docker rotates `json-file` logs at 10 MB and retains five files.
- Root owns the application code and assets. The application user can read them.
- PostgreSQL and Redis images are pinned by tag and digest. The app uses a versioned tag.
- The `backend` network is `internal`. PostgreSQL and Redis have neither internet routes nor published host ports.

### Processes and shutdown

Supervisor runs in the foreground as a non-root user and manages `./app` and `./app queue:work`. It restarts failed processes, sends output to stdout and stderr, and forwards `SIGTERM` for graceful shutdown. If a program exhausts its startup retries, an event listener stops the container with status 1 so Docker's restart policy takes over.

Set timeouts in `.env.prod`. Keep `SERVER_SHUTDOWN_TIMEOUT` (default 25 seconds) below `SERVER_STOP_TIMEOUT` (30 seconds). Set `WORKER_STOP_TIMEOUT` (120 seconds) to more than twice the longest job timeout. Set `APP_STOP_GRACE_PERIOD` (135 seconds) above the longest stop timeout. In a shutdown test with a 12-second job in progress, Docker waited for the job to finish and the container exited successfully.

## Migrations

Use a fresh database for starter v0.5.0. Sessions have their own migration, and the cache and jobs migrations have new names. Running these migrations against a database initialized by the previous starter based on Laravel Go v0.1.1 would try to create tables that already exist.

Deployments run migrations explicitly:

```bash
make prod-migrate     # Run ./app migrate --force in a one-off container with production secrets
make prod-deploy      # Start the databases, migrate, and roll out the new app
```

The `laravel` role owns the application database and can create, alter, and drop tables, indexes, and sequences. It is not a superuser and cannot create roles or production databases. Use the admin account (`pgadmin`) for operations requiring additional privileges, such as installing an untrusted extension:

```bash
docker compose --env-file .env.prod -f docker-compose.prod.yml \
  exec postgres psql -U pgadmin -d laravel -c 'CREATE EXTENSION IF NOT EXISTS pg_trgm'
```

With multiple replicas, run migrations once. Laravel holds a database lock during migration.

### Rollback

Laravel Go migrations are forward-only. Run `make backup` before a deployment with migrations.

1. Prefer backward-compatible schema changes. Add tables or columns, migrate the data, then remove unused structures in a later release.
2. If the schema supports the previous binary, restore the previous `APP_VERSION` and run `make prod-up`.
3. For an incompatible schema, stop the app, [restore the pre-deployment backup](#restore), and start the previous version.

## Queue workers

- Supervisor runs `./app queue:work` in the production app container. Set `QUEUE_WORKER_ARGS` for options such as `--concurrency=4 --queue=high,default`.
- Replacing the container starts workers with the new binary. Use `queue:restart` if you replace the binary in place.
- If a worker stops abruptly, another worker can recover its jobs after about a minute.
- The scheduler is disabled by default. The base app contains an example schedule. To run scheduled tasks, enable `[program:scheduler]` in `docker/supervisor/supervisord.conf` to start `./app schedule:work`.

### Running the worker in a fourth container

To scale workers independently using the same image:

1. Set `command: ["/app/app"]` on the `app` service to run the HTTP server directly.
2. Enable the sample `worker` service in `docker-compose.prod.yml`. Use `command: ["/app/app", "queue:work", "--concurrency=4"]`, the same environment, secrets, and volumes as the app, and only the `backend` network.
3. Scale it with `docker compose ... up -d --scale worker=N`.

## Persistence

Development and production each have named volumes for `postgres-data`, `redis-data`, and `app-storage`. Compose isolates them by project name (`<PROJECT>-dev` and `<PROJECT>-prod`). Data survives container rebuilds and replacements. The Makefile keeps production volumes when stopping the stack.

> **Data loss:** `docker compose down -v` deletes the project's volumes, including the database, Redis sessions and queues, and application storage. Keep `-v` out of production shutdown commands. In development, `make dev-clean` asks for confirmation before deleting volumes.

### PostgreSQL

- Production separates the `pgadmin` maintenance superuser (secret `postgres_admin_password`) from the `laravel` role that owns the `laravel` database (secret `postgres_password`). Local development defaults to `postgres/postgres` for maintenance and `laravel/password` for the application.
- On first startup with an empty volume, `docker/postgres/init/10-app-role.sh` creates the application role and database. It reads the password with `\getenv` and suppresses statement logging during creation. To rotate the password of an existing database, change the role password with `ALTER ROLE laravel PASSWORD '...'` and update its secret file.
- The database uses UTF-8, UTC, the `pg_isready` health check, and `restart: unless-stopped`.
- Network connections use `scram-sha-256`. Local connections inside the database container use the official image's `trust` setting, which allows maintenance through `docker exec`.
- The app connects over the internal Docker network with `sslmode=disable`. Enable TLS for traffic across hosts.

### Redis

One Redis instance stores sessions, queues, and locks in `REDIS_DB=0` and cache entries in `REDIS_CACHE_DB=1`. Leave the database number out of `REDIS_URL` so the two connections use their designated databases.

Redis uses AOF persistence (`appendfsync everysec`), periodic RDB snapshots, a named volume, and `noeviction`. Set `REDIS_MAXMEMORY` to control the memory ceiling. Production requires authentication. `docker/redis/entrypoint.prod.sh` converts the password file into a configuration include on `tmpfs`, keeping the password out of command-line arguments.

When sharing an instance:

- With `noeviction`, reaching the memory limit can cause session writes, job enqueues, and cache writes to fail. Monitor `used_memory` and leave headroom between `REDIS_MAXMEMORY` and `REDIS_MEMORY` for AOF rewrites.
- Cache traffic and queues share CPU and memory. A cache spike can delay jobs.
- `FLUSHDB` on the cache database clears only cache entries. `FLUSHALL` clears every logical database.
- Queue keys have no prefix. Applications or environments sharing an instance need distinct queue databases.
- To scale cache separately, give it its own instance with `allkeys-lru` and keep `noeviction` for queues and sessions.

## Backup and restore

```bash
make backup    # Write backups/<YYYYMMDD-HHMMSS>/{postgres.dump,redis.rdb,storage.tar.gz}
```

The backup uses `pg_dump --format=custom` for PostgreSQL, authenticated `redis-cli --rdb` for a consistent Redis snapshot, and `tar` for application storage. The files have mode `0600`. Git and the Docker build context exclude `backups/`. Copy backups off the host.

### Backing up the application key

`make backup` omits `APP_KEY`. You need the original key to decrypt data and session cookies and verify existing signed URLs. Store the `app_key` file from the external secrets directory in a password vault or encrypt it separately from your data backups:

```bash
gpg --symmetric --cipher-algo AES256 --output app_key.gpg "$HOME/.config/laravel-go/<production-compose-project>/secrets/app_key"
```

### Restore

Run the following commands in the installation directory. Define this helper once in your shell and replace `<timestamp>` with the backup directory name in each example.

```bash
prod() { docker compose --env-file .env.prod -f docker-compose.prod.yml "$@"; }
```

**PostgreSQL.** Restore into the existing database with the application role (`laravel`) as owner:

```bash
prod stop app
prod exec -T postgres pg_restore -U pgadmin -d laravel --clean --if-exists --no-owner --role=laravel \
    --exit-on-error < "backups/<timestamp>/postgres.dump"
prod up -d --no-build --wait app
```

**Redis.** Stage the snapshot in a fresh volume while the live Redis instance continues serving. This command uses the configured production Redis image, validates the RDB, loads its data, waits for the AOF rewrite, and verifies the resulting file:

```bash
make prepare-redis-restore RDB="backups/<timestamp>/redis.rdb"
```

Switch volumes during a maintenance window:

1. Record the current `REDIS_VOLUME` setting in `.env.prod`. By default it is unset. Stop Redis producers and consumers, including the server and worker, with `prod stop app`.
2. Copy the verified `REDIS_VOLUME=...` line into `.env.prod`. Run `prod up -d --no-build --wait redis`. Once Redis is healthy, start the app with `prod up -d --no-build --wait app`. The restored data reflects the time of the snapshot.
3. To roll back, stop the app, restore the previous `REDIS_VOLUME` setting (remove the line if it was unset), then start Redis and the app in that order. The original volume remains available. After rollback, the application will no longer see writes made to the restored volume after the switch.

**Application storage.** The app's root filesystem is read-only. The archive is extracted into its writable `/app/storage` volume:

```bash
prod exec -T app tar -C /app -xzf - < "backups/<timestamp>/storage.tar.gz"
```

## Updating dependencies

- **Laravel Go.** In `make dev-shell`, run `go get go.laravel.com@latest && go mod tidy && go mod verify`. Read `docs/upgrade.md` in the new module with `cat "$(.agents/skills/writing-laravel-go-apps/scripts/docs-path.sh)/upgrade.md"`. Apply each intervening release's changes in order, then run `go vet ./...`, `go test ./...`, and `go run . route:list`. Commit `go.mod` and `go.sum` with the application changes.
- **Frontend.** Use `npm update` or `npm install <package>@<version>` and commit `package-lock.json`. Production runs `npm ci` against the lockfile. The build skips `npm audit` to avoid a dependency on an external audit service.
- **Go and Node.js.** Change `GO_VERSION` or `NODE_VERSION` and the matching SHA-256 checksums in `Dockerfile`. Go publishes hashes at `https://go.dev/dl/?mode=json`. Node.js publishes them at `https://nodejs.org/dist/v<version>/SHASUMS256.txt`. Check the `go` directive in `go.mod` and `engines` in `package.json`.
- **Laravel CLI.** Download `laravel-cli-installer.sh` from the chosen [CLI release](https://github.com/laravel/cli-releases/releases) and review it. Update `LARAVEL_INSTALLER_URL` in `Dockerfile` to the versioned release URL and set `LARAVEL_INSTALLER_SHA256` to the result of `shasum -a 256 laravel-cli-installer.sh`.
- **PostgreSQL and Redis.** Update each image tag and digest together. Use `docker buildx imagetools inspect postgres:<tag>` to find the digest. A PostgreSQL major upgrade requires `pg_upgrade` or dump and restore before using the data with the new image.
- **Base image and system packages.** The `ubuntu:26.04` tag tracks updates within 26.04. APT packages such as Supervisor, curl, and certificates also receive security updates. Run `make prod-build PULL=1` to pick up a newer base and publish a new `APP_VERSION`. For bit-for-bit reproducibility, also pin the base image digest (`FROM ubuntu:26.04@sha256:...`) and use an APT repository snapshot.

## Troubleshooting

| Symptom | Cause or action |
|---|---|
| `Bind for ...:5173 failed: port is already allocated` | Another process owns the host port. Change the affected `VITE_PORT` or `APP_PORT` in `.env.dev`. |
| `Pool overlaps with other one on this address space` | Choose a free `/24` for `EDGE_SUBNET` in `.env.prod`. |
| First `make dev` is slow | Air and dependencies compile on first use. `make init` warms the cache. Follow progress with `make dev-logs`. |
| Missing styles or an unreachable Vite server | A stale `public/hot` can point to an old server. Run `make dev` to clear it on startup. Check `VITE_PORT` and `VITE_HMR_HOST`. |
| Host edits do not reload | Set `VITE_USE_POLLING=true` in `.env.dev` and run `make dev`. Air relies on file events for Go changes. Docker Desktop supported those events without polling in testing. |
| `permission denied` reading `/run/secrets/...` | Match `SECRETS_GID` in `.env.prod` to the group owning the external secret files. On SELinux hosts, label that directory for container access. |
| `config: APP_KEY_FILE ... doesn't exist/is empty` | Run `make secrets` and check permissions in the reported external directory. |
| `400 The host ... isn't trusted` | Set `APP_URL` to match the request's `Host`. |
| Incorrect client IP or scheme behind a proxy | Include the proxy's address in `TRUSTED_PROXIES`. The default is `EDGE_SUBNET`. |
| `DENIED Redis is running in protected mode` | Redis 8 rejects non-loopback clients without a password. Development Compose passes `--protected-mode no`. Production uses a password. |
| Production `app` is `unhealthy` | Run `make prod-health` to identify the failing HTTP, PostgreSQL, or Redis check. |
| Existing database still uses the old password | Initialization scripts run only on an empty volume. Change the password with `ALTER ROLE`. |
| Low disk space | Check usage with `docker system df`. Use `docker builder prune` to clear unused build cache. |

## Known beta limitations

- The framework is on 0.x. APIs, commands, and configuration may change between minor releases. The project pins the module and CLI installer. See [Updating dependencies](#updating-dependencies).
- Migrations are forward-only. See [Rollback](#rollback).
- `GET /up` checks the HTTP server. The repository's readiness script checks dependencies.
- On first use, `laravel dev` downloads and compiles tools for Air and requires network access.
- Inertia SSR is disabled (`INERTIA_SSR=false`). To enable it, include Node.js and `bootstrap/ssr/` in the production image.
- Application storage is local. For uploads shared across replicas, use an S3-compatible disk (`FILESYSTEM_DISK`).
- The three-service layout runs the server and worker under Supervisor in the same container. They share CPU, memory, and restart policy. Move the worker to a separate service to scale it independently.
- Cache, sessions, and queues share one Redis instance. See the [Redis configuration and limits](#redis).

## Repository layout

```text
Dockerfile                    Multi-stage build: base, toolchain, development, builder, production
docker-compose.dev.yml        Standalone development stack
docker-compose.prod.yml       Standalone production stack
Makefile                      Day-to-day operations (make help)
.env.example                  Application settings template for .env
.env.dev.example              Development container settings template for .env.dev
.env.prod.example             Production settings template for .env.prod, without credentials
.dockerignore                 Excludes secrets, .env files, backups, dependencies, and build output
docker/
  scripts/
    bootstrap.sh              Create or merge the application on initial setup
    entrypoint.dev.sh         Prepare the project and run laravel dev
    entrypoint.prod.sh        Validate mounted secrets and start Supervisor
    migrate.sh                Run laravel migrate in dev or ./app migrate --force in production
    generate-secrets.sh       Generate production credentials and keep existing keys
    prepare-redis-restore.sh  Validate a Redis snapshot and prepare a fresh volume
    healthcheck.sh            Application liveness and readiness checks
    lib.sh                    Shared shell functions
  supervisor/
    supervisord.conf          Run the server and worker in the foreground as a non-root user
    exit-on-fatal.sh          Stop the container when a process exhausts its startup retries
  postgres/init/              10-app-role.sh creates the application role and database
  redis/
    redis.conf                AOF persistence, noeviction, and memory settings
    entrypoint.prod.sh        Supply the Redis password from its mounted secret
secrets/.gitignore            Protect credentials from older installations
bootstrap/runtime.go          Configure file-based secrets and trusted proxies
services/credentials.go       Read credentials from files
vite.config.ts                Docker settings for the Vite host, port, HMR, and polling
```

`AGENTS.md` and `.agents/skills/` document the application conventions supplied by the framework. To locate the documentation for the installed version, run `.agents/skills/writing-laravel-go-apps/scripts/docs-path.sh` inside `make dev-shell`.
