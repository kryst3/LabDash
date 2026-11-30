#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="${APP_DIR:-/opt/labdash}"
APP_USER="${APP_USER:-labdash}"
SERVICE="${SERVICE:-$APP_USER}"
ENV_FILE="${ENV_FILE:-/etc/${APP_USER}.env}"
DOMAIN="${DOMAIN-}"
PROJECT_NAME="${PROJECT_NAME:-labdash}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/labdash}"
PORT="${PORT:-5000}"
BACKUP=""
STAGE=""
ENV_FILE_EXISTED=0
DOTENV_EXISTED=0
DOTENV_TOUCHED=0
APP_WAS_ENABLED=0
APP_WAS_ACTIVE=0
CADDY_WAS_ENABLED=0
CADDY_WAS_ACTIVE=0
TIMER_WAS_ENABLED=0
TIMER_WAS_ACTIVE=0
COMPOSE_STARTED=0
MIGRATION_COMPLETE=0
QUIET_REQUESTED=0

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

read_setting() {
    local file="$1" key="$2"
    [ -f "$file" ] || return 0
    awk -v key="$key" '
        index($0, key "=") == 1 {
            sub("^[^=]*=", "")
            print
            exit
        }
    ' "$file"
}

restore_systemd() {
    systemctl daemon-reload >/dev/null 2>&1 || true
    if [ "$APP_WAS_ENABLED" -eq 1 ]; then
        systemctl enable "$SERVICE" >/dev/null 2>&1 || true
    fi
    if [ "$APP_WAS_ACTIVE" -eq 1 ]; then
        systemctl start "$SERVICE" >/dev/null 2>&1 || true
    fi
    if [ "$CADDY_WAS_ENABLED" -eq 1 ]; then
        systemctl enable caddy >/dev/null 2>&1 || true
    fi
    if [ "$CADDY_WAS_ACTIVE" -eq 1 ]; then
        systemctl start caddy >/dev/null 2>&1 || true
    fi
    if [ "$TIMER_WAS_ENABLED" -eq 1 ]; then
        systemctl enable labdash-power-thermal-check.timer >/dev/null 2>&1 || true
    fi
    if [ "$TIMER_WAS_ACTIVE" -eq 1 ]; then
        systemctl start labdash-power-thermal-check.timer >/dev/null 2>&1 || true
    fi
}

rollback() {
    local status=$?
    trap - EXIT

    if [ "$MIGRATION_COMPLETE" -ne 1 ]; then
        if [ "$COMPOSE_STARTED" -eq 1 ]; then
            docker compose -p "$PROJECT_NAME" down >/dev/null 2>&1 || true
        fi
        if [ "$QUIET_REQUESTED" -eq 1 ]; then
            printf 'normal\n' > /run/labdash-power-profile/request 2>/dev/null || true
            systemctl start labdash-power-thermal-check.service >/dev/null 2>&1 || true
        fi
        restore_systemd
        if [ "$DOTENV_TOUCHED" -eq 1 ]; then
            if [ "$DOTENV_EXISTED" -eq 0 ]; then
                rm -f "$APP_DIR/.env"
            elif [ -f "$BACKUP/.env.before-conversion" ]; then
                cp -p "$BACKUP/.env.before-conversion" "$APP_DIR/.env"
            fi
        fi
        printf 'Migration did not complete; systemd has been restored where possible.\n' >&2
        [ -z "$BACKUP" ] || printf 'Migration backup retained at %s\n' "$BACKUP" >&2
    fi

    [ -z "$STAGE" ] || rm -rf "$STAGE"
    exit "$status"
}
trap rollback EXIT

[ "$(id -u)" -eq 0 ] || die "run with sudo: sudo bash $0"
[[ "$APP_DIR" =~ ^/[A-Za-z0-9._/-]+$ ]] || die "APP_DIR must be a simple absolute path"
[[ "$APP_USER" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]] || die "APP_USER must be a valid system username"
[[ "$SERVICE" =~ ^[A-Za-z0-9_.@:-]+$ ]] || die "SERVICE must be a valid systemd unit name"
[[ "$PROJECT_NAME" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "PROJECT_NAME must be lowercase letters, digits, hyphens, or underscores"
[[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] \
    || die "PORT must be a number from 1 to 65535"
id "$APP_USER" >/dev/null 2>&1 || die "systemd application user '$APP_USER' does not exist"
[ -d "$APP_DIR/instance" ] || die "application data directory not found: $APP_DIR/instance"
for file in Dockerfile compose.yaml Caddyfile requirements.txt app.py templates/login.html templates/dashboard.html \
    static/dashboard.js static/login.js static/vendor/7.css; do
    [ -f "$APP_DIR/$file" ] || die "required Compose application file is missing: $APP_DIR/$file"
done
command -v systemctl >/dev/null || die "systemd is required"
command -v curl >/dev/null || die "curl is required for the final HTTPS check"
command -v docker >/dev/null || die "Docker is not installed"
docker compose version >/dev/null 2>&1 || die "Docker Compose plugin is required"
docker info >/dev/null 2>&1 || die "Docker daemon is unavailable"
systemctl cat "$SERVICE" >/dev/null 2>&1 || die "systemd unit '$SERVICE' was not found"
systemctl is-active --quiet "$SERVICE" || die "systemd service '$SERVICE' must be active before migration"
if docker compose -p "$PROJECT_NAME" ps -q 2>/dev/null | grep -q .; then
    die "Compose project '$PROJECT_NAME' already has containers; refusing to alter an existing stack"
fi
if docker volume inspect "${PROJECT_NAME}_labdash-data" >/dev/null 2>&1; then
    die "Docker volume '${PROJECT_NAME}_labdash-data' already exists; inspect it before migrating to avoid overwriting data"
fi

if [ -z "$DOMAIN" ]; then
    DOMAIN="$(read_setting "$ENV_FILE" DOMAIN)"
fi
[[ "$DOMAIN" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)(\.([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?))+$ ]] \
    || die "set DOMAIN to your public hostname, for example DOMAIN=dash.example.com"
SECRET_KEY="$(read_setting "$ENV_FILE" SECRET_KEY)"
[ -n "$SECRET_KEY" ] || die "SECRET_KEY was not found in $ENV_FILE"
[[ "$SECRET_KEY" =~ ^[A-Za-z0-9._-]+$ ]] \
    || die "SECRET_KEY contains characters that cannot be safely preserved in Compose .env"

if [ -f "$APP_DIR/.env" ]; then
    DOTENV_EXISTED=1
    existing_secret="$(read_setting "$APP_DIR/.env" SECRET_KEY)"
    existing_domain="$(read_setting "$APP_DIR/.env" DOMAIN)"
    [ -z "$existing_secret" ] || [ "$existing_secret" = "$SECRET_KEY" ] \
        || die "$APP_DIR/.env has a different SECRET_KEY; resolve it before migration"
    [ -z "$existing_domain" ] || [ "$existing_domain" = "$DOMAIN" ] \
        || die "$APP_DIR/.env has a different DOMAIN; resolve it before migration"
fi
[ -f "$ENV_FILE" ] && ENV_FILE_EXISTED=1
if systemctl is-enabled --quiet "$SERVICE"; then APP_WAS_ENABLED=1; fi
if systemctl is-enabled --quiet caddy; then CADDY_WAS_ENABLED=1; fi
if systemctl is-active --quiet caddy; then CADDY_WAS_ACTIVE=1; fi
if systemctl is-enabled --quiet labdash-power-thermal-check.timer; then TIMER_WAS_ENABLED=1; fi
if systemctl is-active --quiet labdash-power-thermal-check.timer; then TIMER_WAS_ACTIVE=1; fi

STAGE="$(mktemp -d)"
install -d -m 700 "$BACKUP_DIR"
BACKUP="$BACKUP_DIR/docker-migration-$(date -u +%Y%m%dT%H%M%SZ)-$$"
install -d -m 700 "$BACKUP"
if [ "$ENV_FILE_EXISTED" -eq 1 ]; then
    cp -p "$ENV_FILE" "$BACKUP/systemd-env"
    chmod 600 "$BACKUP/systemd-env"
fi
if [ "$DOTENV_EXISTED" -eq 1 ]; then
    cp -p "$APP_DIR/.env" "$BACKUP/.env.before-conversion"
    chmod 600 "$BACKUP/.env.before-conversion"
fi

umask 077
DOTENV_TOUCHED=1
printf 'SECRET_KEY=%s\nDOMAIN=%s\nCOMPOSE_PROJECT_NAME=%s\n' \
    "$SECRET_KEY" "$DOMAIN" "$PROJECT_NAME" > "$APP_DIR/.env"
chmod 600 "$APP_DIR/.env"
cd "$APP_DIR"
docker compose -p "$PROJECT_NAME" config --quiet
docker compose -p "$PROJECT_NAME" build app

printf 'Backing up current data and preparing the persistent Docker volume...\n'
systemctl stop "$SERVICE"
tar -czf "$BACKUP/instance.tar.gz" -C "$APP_DIR" instance \
    || die "could not create a consistent instance data backup"
chmod 600 "$BACKUP/instance.tar.gz"
if [ "$TIMER_WAS_ACTIVE" -eq 1 ]; then
    systemctl stop labdash-power-thermal-check.timer
fi
if [ -f /run/labdash-power-profile/request ] && [ -x /usr/local/libexec/labdash-power-profile ]; then
    rm -f /run/labdash-power-profile/request
fi
if [ -x /usr/local/libexec/labdash-power-profile ] \
    && { [ -f /var/lib/labdash-power-profile/original-profile ] \
        || [ -f /var/lib/labdash-power-profile/original-cpu-max-frequencies ]; }; then
    printf 'normal\n' > /run/labdash-power-profile/request
    QUIET_REQUESTED=1
    systemctl start labdash-power-thermal-check.service \
        || die "could not restore the normal power profile; aborting migration"
    for attempt in $(seq 1 10); do
        [ ! -f /var/lib/labdash-power-profile/original-profile ] \
            && [ ! -f /var/lib/labdash-power-profile/original-cpu-max-frequencies ] && break
        sleep 1
    done
    [ ! -f /var/lib/labdash-power-profile/original-profile ] \
        && [ ! -f /var/lib/labdash-power-profile/original-cpu-max-frequencies ] \
        || die "quiet mode is still active; refusing migration"
    QUIET_REQUESTED=0
fi

COPY_INSTANCE='import os, shutil, stat; source="/migration"; destination="/app/instance"; os.makedirs(destination, mode=0o700, exist_ok=True)
for root, dirs, files in os.walk(source, followlinks=False):
 dirs[:] = [name for name in dirs if not os.path.islink(os.path.join(root, name))]
 relative = os.path.relpath(root, source)
 target = destination if relative == "." else os.path.join(destination, relative)
 os.makedirs(target, exist_ok=True)
 for name in files:
  src = os.path.join(root, name)
  if stat.S_ISREG(os.stat(src, follow_symlinks=False).st_mode):
   shutil.copy2(src, os.path.join(target, name))'
docker compose -p "$PROJECT_NAME" run --rm --no-deps \
    --volume "$APP_DIR/instance:/migration:ro" \
    --entrypoint python app -c "$COPY_INSTANCE" \
    || die "could not copy the existing instance data into the Docker volume"

printf 'Starting Compose and checking health...\n'
if [ "$CADDY_WAS_ACTIVE" -eq 1 ]; then
    systemctl stop caddy
fi
systemctl disable "$SERVICE"
if [ "$CADDY_WAS_ENABLED" -eq 1 ]; then systemctl disable caddy; fi
if [ "$TIMER_WAS_ENABLED" -eq 1 ]; then systemctl disable labdash-power-thermal-check.timer; fi

COMPOSE_STARTED=1
docker compose -p "$PROJECT_NAME" up -d
APP_CONTAINER="$(docker compose -p "$PROJECT_NAME" ps -q app)"
[ -n "$APP_CONTAINER" ] || die "Compose did not create the LabDash app container"
for attempt in $(seq 1 90); do
    health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$APP_CONTAINER" 2>/dev/null || true)"
    [ "$health" = healthy ] && break
    [ "$health" != unhealthy ] || die "LabDash app container is unhealthy"
    sleep 2
done
[ "${health:-}" = healthy ] || die "LabDash app did not become healthy"
CADDY_CONTAINER="$(docker compose -p "$PROJECT_NAME" ps -q caddy)"
[ -n "$CADDY_CONTAINER" ] || die "Compose did not create the Caddy container"
docker inspect --format '{{.State.Running}}' "$CADDY_CONTAINER" | grep -qx true \
    || die "Caddy did not remain running"
https_ready=0
for attempt in $(seq 1 60); do
    if curl --silent --fail --insecure --max-time 10 \
        --resolve "$DOMAIN:443:127.0.0.1" "https://$DOMAIN/login" >/dev/null 2>&1; then
        https_ready=1
        break
    fi
    sleep 2
done
[ "$https_ready" -eq 1 ] || die "Caddy did not serve the HTTPS login page; check DNS, firewall access, and Caddy logs"

MIGRATION_COMPLETE=1
COMPOSE_STARTED=0
printf 'Migration complete.\n'
printf 'Backups: %s\n' "$BACKUP"
printf 'Compose project: %s (run commands from %s)\n' "$PROJECT_NAME" "$APP_DIR"
printf 'HTTPS URL: https://%s\n' "$DOMAIN"
printf 'Systemd unit is disabled but preserved. To roll back: docker compose -p %s down, then systemctl enable --now %s\n' \
    "$PROJECT_NAME" "$SERVICE"
if [ "$CADDY_WAS_ENABLED" -eq 1 ]; then
    printf 'The old Caddy unit was enabled; re-enable it during rollback with: systemctl enable --now caddy\n'
fi
if [ "$TIMER_WAS_ENABLED" -eq 1 ]; then
    printf 'The old thermal timer was enabled; re-enable it during rollback with: systemctl enable --now labdash-power-thermal-check.timer\n'
fi
printf 'Check public HTTPS and login before removing the backup or the old systemd files.\n'
