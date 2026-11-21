#!/bin/sh
# PgBouncer container entrypoint.
#
# Two modes:
#   1. Config file mode (default): run PgBouncer with the config file passed as
#      the first argument (or /etc/pgbouncer/pgbouncer.ini). Nothing is written,
#      so this mode works with a read-only root filesystem.
#   2. Environment mode: when DATABASES_RAW, DATABASES or DATABASES_HOST is set,
#      generate the config from DATABASES_* / PGBOUNCER_* variables. This is
#      compatible with the pgbouncer/pgbouncer community image.
#
# PGBOUNCER_CONFIG_FILE overrides the generated/used config path.

set -eu

PGBOUNCER_BIN=/opt/pgbouncer/pgbouncer
DEFAULT_CONFIG_FILE=/etc/pgbouncer/pgbouncer.ini
CONFIG_FILE="${PGBOUNCER_CONFIG_FILE:-${1:-$DEFAULT_CONFIG_FILE}}"

log() {
    printf '%s\n' "$*" >&2
}

has_env() {
    printenv "$1" >/dev/null 2>&1
}

generate_config() {
    umask 077

    config_dir=$(dirname "$CONFIG_FILE")
    if ! mkdir -p "$config_dir" 2>/dev/null; then
        log "ERROR: cannot create config directory '$config_dir'."
        log "Mount a writable directory or set PGBOUNCER_CONFIG_FILE to a writable path."
        exit 1
    fi

    if ! : >"$CONFIG_FILE" 2>/dev/null; then
        log "ERROR: cannot write config file '$CONFIG_FILE'."
        log "The environment mode writes this file at startup. With a read-only"
        log "mount, use PGBOUNCER_CONFIG_FILE=/tmp/pgbouncer.ini, or bypass this"
        log "entrypoint with: /opt/pgbouncer/pgbouncer /etc/pgbouncer/pgbouncer.ini"
        exit 1
    fi

    {
        printf '%s\n' '[databases]'

        if [ -n "${DATABASES_RAW:-}" ]; then
            printf '%s\n' "$DATABASES_RAW" | tr '|' '\n'
        elif [ -n "${DATABASES:-}" ]; then
            printf '%s\n' "$DATABASES" | tr '|,' '\n'
        elif [ -n "${DATABASES_HOST:-}" ]; then
            entry="${DATABASES_CLIENT_SIDE_DBNAME:-*} = host=${DATABASES_HOST} port=${DATABASES_PORT:-5432}"
            entry="$entry${DATABASES_USER:+ user=${DATABASES_USER}}"
            entry="$entry${DATABASES_PASSWORD:+ password=${DATABASES_PASSWORD}}"
            entry="$entry${DATABASES_DBNAME:+ dbname=${DATABASES_DBNAME}}"
            entry="$entry${DATABASES_AUTH_USER:+ auth_user=${DATABASES_AUTH_USER}}"
            entry="$entry${DATABASES_POOL_SIZE:+ pool_size=${DATABASES_POOL_SIZE}}"
            entry="$entry${DATABASES_RESERVE_POOL:+ reserve_pool=${DATABASES_RESERVE_POOL}}"
            entry="$entry${DATABASES_CONNECT_QUERY:+ connect_query=${DATABASES_CONNECT_QUERY}}"
            entry="$entry${DATABASES_POOL_MODE:+ pool_mode=${DATABASES_POOL_MODE}}"
            entry="$entry${DATABASES_MAX_DB_CONNECTIONS:+ max_db_connections=${DATABASES_MAX_DB_CONNECTIONS}}"
            entry="$entry${DATABASES_CLIENT_ENCODING:+ client_encoding=${DATABASES_CLIENT_ENCODING}}"
            entry="$entry${DATABASES_DATESTYLE:+ datestyle=${DATABASES_DATESTYLE}}"
            entry="$entry${DATABASES_TIMEZONE:+ timezone=${DATABASES_TIMEZONE}}"
            printf '%s\n' "$entry"
        fi

        printf '\n%s\n' '[pgbouncer]'

        # Defaults match the pgbouncer/pgbouncer community image.
        if ! has_env PGBOUNCER_LISTEN_ADDR; then printf '%s\n' 'listen_addr = 0.0.0.0'; fi
        if ! has_env PGBOUNCER_AUTH_TYPE; then printf '%s\n' 'auth_type = any'; fi
        if ! has_env PGBOUNCER_ADMIN_USERS; then printf '%s\n' 'admin_users = postgres'; fi
        if ! has_env PGBOUNCER_IGNORE_STARTUP_PARAMETERS; then
            printf '%s\n' 'ignore_startup_parameters = extra_float_digits'
        fi

        # PGBOUNCER_<KEY> becomes <key> = <value>, sorted for stable output.
        env | LC_ALL=C sort | while IFS='=' read -r name value; do
            case "$name" in
                PGBOUNCER_CONFIG_FILE|PGBOUNCER_CONFIG_DIR) continue ;;
                PGBOUNCER_*)
                    key=$(printf '%s' "${name#PGBOUNCER_}" | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz')
                    printf '%s = %s\n' "$key" "$value"
                    ;;
            esac
        done
    } >>"$CONFIG_FILE"

    chmod 0600 "$CONFIG_FILE" 2>/dev/null || true
}

if [ -n "${DATABASES_RAW:-}" ] || [ -n "${DATABASES:-}" ] || [ -n "${DATABASES_HOST:-}" ]; then
    log "Generating PgBouncer config at ${CONFIG_FILE} from environment"
    generate_config

    if [ -z "${QUIET:-}" ]; then
        log "Generated config (passwords redacted):"
        sed 's/password[[:space:]]*=[[:space:]]*.*/password = ***/g' "$CONFIG_FILE" >&2
    fi
elif [ ! -f "$CONFIG_FILE" ]; then
    log "ERROR: config file '${CONFIG_FILE}' not found."
    log "Mount a pgbouncer.ini or provide DATABASES_RAW/DATABASES/DATABASES_HOST."
    exit 1
fi

log "Starting PgBouncer with ${CONFIG_FILE}"
if [ -n "${QUIET:-}" ]; then
    exec "$PGBOUNCER_BIN" -q "$CONFIG_FILE"
else
    exec "$PGBOUNCER_BIN" "$CONFIG_FILE"
fi
