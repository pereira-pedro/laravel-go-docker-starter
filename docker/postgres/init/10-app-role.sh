#!/bin/bash
# Executed by the official postgres image when the data directory is initialised for the
# first time (an empty volume). It never runs again on an existing database.
#
# POSTGRES_USER / POSTGRES_PASSWORD(_FILE) define the ADMIN superuser, used for
# maintenance only: the application never connects with it. This script creates the
# application's own role and the database that role owns:
#
#   APP_DB_USER, APP_DB_NAME     role and database to create (required; nothing happens when unset)
#   APP_DB_PASSWORD_FILE         file holding the role's password (a Docker secret in production)
#   APP_DB_PASSWORD              or the password itself (development only)
#   APP_DB_CREATEDB=true         development only: lets the test suite create its laravel_test_N databases
#
# The application role is not a superuser and cannot create roles. Because it owns its
# database, the migrations it runs (CREATE/ALTER/DROP TABLE, indexes, sequences) work.
# Anything that needs superuser rights, such as CREATE EXTENSION for a non-trusted
# extension, must be done by the admin account.
#
# Wrapped in a function and using `return` so it behaves the same whether the image
# executes it or sources it (when the executable bit is missing).

create_application_role() {
    if [ -z "${APP_DB_USER:-}" ]; then
        echo "10-app-role: APP_DB_USER is not set, skipping"
        return 0
    fi
    if [ -z "${APP_DB_NAME:-}" ]; then
        echo "10-app-role: APP_DB_NAME is required" >&2
        return 1
    fi

    local password="${APP_DB_PASSWORD:-}"
    if [ -n "${APP_DB_PASSWORD_FILE:-}" ]; then
        if [ ! -s "$APP_DB_PASSWORD_FILE" ]; then
            echo "10-app-role: secret $APP_DB_PASSWORD_FILE is missing or empty" >&2
            return 1
        fi
        password="$(cat "$APP_DB_PASSWORD_FILE")"
    fi
    if [ -z "$password" ]; then
        echo "10-app-role: APP_DB_PASSWORD_FILE (or APP_DB_PASSWORD) is required" >&2
        return 1
    fi

    local createdb=NOCREATEDB
    [ "${APP_DB_CREATEDB:-false}" = "true" ] && createdb=CREATEDB

    # The password travels in the environment of this single psql process and is read with
    # \getenv, so it is never part of a command line.
    APP_DB_PASSWORD="$password" psql -v ON_ERROR_STOP=1 \
        --username "$POSTGRES_USER" --dbname postgres \
        -v app_user="$APP_DB_USER" -v app_db="$APP_DB_NAME" -v createdb="$createdb" <<'SQL' || return $?
\getenv app_password APP_DB_PASSWORD

-- Keep the password out of the server log, even when a statement fails.
SET log_statement = 'none';
SET log_min_error_statement = 'panic';

SELECT format('CREATE ROLE %I LOGIN NOSUPERUSER NOCREATEROLE NOREPLICATION NOBYPASSRLS %s PASSWORD %L',
              :'app_user', :'createdb', :'app_password') \gexec
SELECT format('CREATE DATABASE %I OWNER %I ENCODING ''UTF8''', :'app_db', :'app_user') \gexec

-- Nobody but the owner (and superusers) can connect to the application database.
SELECT format('REVOKE ALL ON DATABASE %I FROM PUBLIC', :'app_db') \gexec
SQL

    # A role that cannot create databases has no business in the maintenance database.
    # Development keeps it open: the framework's test suite connects there to create its
    # laravel_test_N databases.
    if [ "$createdb" = "NOCREATEDB" ]; then
        psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
            -c 'REVOKE CONNECT ON DATABASE postgres FROM PUBLIC' || return $?
    fi

    echo "10-app-role: role '${APP_DB_USER}' and database '${APP_DB_NAME}' created"
}

create_application_role
