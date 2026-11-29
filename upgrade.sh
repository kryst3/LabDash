#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="${APP_DIR:-/opt/labdash}"
APP_USER="${APP_USER:-labdash}"
SERVICE="${SERVICE:-$APP_USER}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/labdash}"
STAGE=""
BACKUP=""
SERVICE_STOPPED=0
BACKUP_READY=0
SUCCESS=0
DASHBOARD_JS_EXISTED=0
LOGIN_JS_EXISTED=0

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

rollback() {
    local original_status=$?
    trap - EXIT

    if [ "$SUCCESS" -ne 1 ] && [ "$SERVICE_STOPPED" -eq 1 ]; then
        printf 'Upgrade failed; restoring the previous application files.\n' >&2
        systemctl stop "$SERVICE" >/dev/null 2>&1 || true
        if [ "$BACKUP_READY" -eq 1 ]; then
            tar -xzf "$BACKUP" -C "$APP_DIR" app.py templates static || true
            [ "$DASHBOARD_JS_EXISTED" -eq 1 ] || rm -f "$APP_DIR/static/dashboard.js"
            [ "$LOGIN_JS_EXISTED" -eq 1 ] || rm -f "$APP_DIR/static/login.js"
            chown -R "$APP_USER:$APP_GROUP" "$APP_DIR/templates" "$APP_DIR/static" 2>/dev/null || true
            chown "$APP_USER:$APP_GROUP" "$APP_DIR/app.py" 2>/dev/null || true
        fi
        systemctl start "$SERVICE" >/dev/null 2>&1 || true
    fi

    [ -z "$STAGE" ] || rm -rf "$STAGE"
    exit "$original_status"
}
trap rollback EXIT

[ "$(id -u)" -eq 0 ] || die "run with sudo: sudo bash $0"
[[ "$APP_DIR" = /* ]] || die "APP_DIR must be an absolute path"
id "$APP_USER" >/dev/null 2>&1 || die "service user '$APP_USER' does not exist"
APP_GROUP="$(id -gn "$APP_USER")"
[ -d "$APP_DIR" ] || die "application directory not found: $APP_DIR"
[ -f "$APP_DIR/app.py" ] || die "app.py not found in $APP_DIR"
[ -d "$APP_DIR/templates" ] && [ -d "$APP_DIR/static" ] || die "templates or static directory not found in $APP_DIR"
[ -d "$APP_DIR/instance" ] || die "instance directory not found in $APP_DIR"
[ -x "$APP_DIR/venv/bin/python" ] || die "virtualenv Python not found at $APP_DIR/venv/bin/python"
systemctl cat "$SERVICE" >/dev/null 2>&1 || die "systemd service '$SERVICE' was not found"
command -v tar >/dev/null || die "tar is required"
command -v base64 >/dev/null || die "base64 is required"
command -v awk >/dev/null || die "awk is required"

STAGE="$(mktemp -d)"
mkdir "$STAGE/payload"
PAYLOAD_LINE="$(awk '$0 == "__LABDASH_UPGRADE_PAYLOAD__" { print NR; exit }' "$0")"
[ -n "$PAYLOAD_LINE" ] || die "embedded upgrade payload is missing"
tail -n "+$((PAYLOAD_LINE + 1))" "$0" | base64 -d | tar -xzf - -C "$STAGE/payload" \
    || die "could not unpack the embedded upgrade payload"
for file in app.py templates/dashboard.html templates/login.html static/dashboard.js static/login.js; do
    [ -f "$STAGE/payload/$file" ] || die "upgrade payload is missing $file"
done
"$APP_DIR/venv/bin/python" -m py_compile "$STAGE/payload/app.py" \
    || die "updated app.py failed the Python syntax check"

install -d -m 700 "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
BACKUP="$BACKUP_DIR/labdash-$(date -u +%Y%m%dT%H%M%SZ)-$$.tar.gz"
[ -f "$APP_DIR/static/dashboard.js" ] && DASHBOARD_JS_EXISTED=1
[ -f "$APP_DIR/static/login.js" ] && LOGIN_JS_EXISTED=1

printf 'Stopping %s...\n' "$SERVICE"
systemctl stop "$SERVICE"
SERVICE_STOPPED=1

tar -czf "$BACKUP" -C "$APP_DIR" app.py templates static instance \
    || die "could not create a complete backup"
chmod 600 "$BACKUP"
BACKUP_READY=1

printf 'Installing application files...\n'
install -o "$APP_USER" -g "$APP_GROUP" -m 0644 \
    "$STAGE/payload/app.py" "$APP_DIR/app.py"
install -d -o "$APP_USER" -g "$APP_GROUP" "$APP_DIR/templates" "$APP_DIR/static"
for file in templates/dashboard.html templates/login.html static/dashboard.js static/login.js; do
    install -o "$APP_USER" -g "$APP_GROUP" -m 0644 \
        "$STAGE/payload/$file" "$APP_DIR/$file"
done

printf 'Starting %s...\n' "$SERVICE"
systemctl start "$SERVICE"
for attempt in $(seq 1 15); do
    sleep 1
    if systemctl is-active --quiet "$SERVICE"; then
        SUCCESS=1
        SERVICE_STOPPED=0
        printf 'Upgrade complete. Backup: %s\n' "$BACKUP"
        exit 0
    fi
done

systemctl status --no-pager "$SERVICE" >&2 || true
die "service did not become active; the previous app files will be restored"

__LABDASH_UPGRADE_PAYLOAD__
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
EiRIkCBBggQJEiRI8H+HPwHDfzb1AHgAAA==
