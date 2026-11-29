#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="${APP_DIR:-/opt/labdash}"
APP_USER="${APP_USER:-labdash}"
SERVICE="${SERVICE:-$APP_USER}"
PORT="${PORT:-5000}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/labdash}"
STAGE=""
BACKUP=""
CONFIG_BACKUP=""
SERVICE_STOPPED=0
BACKUP_READY=0
SUCCESS=0
TIMER_WAS_ENABLED=0
TIMER_WAS_ACTIVE=0

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

restore_config() {
    local config_root="$1" absent_list="$2" path
    tar -xzf "$CONFIG_BACKUP" -C "$config_root"
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        rm -rf "$path"
    done < "$absent_list"
    cp -a "$config_root/." /
}

rollback() {
    local original_status=$?
    trap - EXIT

    if [ "$SUCCESS" -ne 1 ] && [ "$SERVICE_STOPPED" -eq 1 ]; then
        printf 'Upgrade failed; restoring the previous app and service configuration.\n' >&2
        systemctl stop "$SERVICE" >/dev/null 2>&1 || true
        if [ "$BACKUP_READY" -eq 1 ]; then
            tar -xzf "$BACKUP" -C "$APP_DIR" || true
            restore_config "$STAGE/config-restore" "$STAGE/config-absent" || true
            systemctl daemon-reload || true
        fi
        if [ "$TIMER_WAS_ENABLED" -eq 1 ]; then
            systemctl enable labdash-power-thermal-check.timer >/dev/null 2>&1 || true
        else
            systemctl disable labdash-power-thermal-check.timer >/dev/null 2>&1 || true
        fi
        if [ "$TIMER_WAS_ACTIVE" -eq 1 ]; then
            systemctl start labdash-power-thermal-check.timer >/dev/null 2>&1 || true
        else
            systemctl stop labdash-power-thermal-check.timer >/dev/null 2>&1 || true
        fi
        systemctl start "$SERVICE" >/dev/null 2>&1 || true
    fi

    [ -z "$STAGE" ] || rm -rf "$STAGE"
    exit "$original_status"
}
trap rollback EXIT

[ "$(id -u)" -eq 0 ] || die "run with sudo: sudo bash $0"
[[ "$APP_DIR" =~ ^/[A-Za-z0-9._/-]+$ ]] || die "APP_DIR must be a simple absolute path"
[[ "$APP_USER" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]] || die "APP_USER must be a valid system username"
[[ "$SERVICE" =~ ^[A-Za-z0-9_.@:-]+$ ]] || die "SERVICE must be a valid systemd unit name"
[[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] \
    || die "PORT must be a number from 1 to 65535"
id "$APP_USER" >/dev/null 2>&1 || die "service user '$APP_USER' does not exist"
APP_GROUP="$(id -gn "$APP_USER")"
[ -d "$APP_DIR" ] || die "application directory not found: $APP_DIR"
[ -f "$APP_DIR/app.py" ] || die "app.py not found in $APP_DIR"
[ -d "$APP_DIR/instance" ] || die "instance directory not found in $APP_DIR"
[ -x "$APP_DIR/venv/bin/python" ] || die "virtualenv Python not found at $APP_DIR/venv/bin/python"
systemctl cat "$SERVICE" >/dev/null 2>&1 || die "systemd service '$SERVICE' was not found"
for command in tar base64 awk systemd-tmpfiles install; do
    command -v "$command" >/dev/null || die "$command is required"
done

STAGE="$(mktemp -d)"
mkdir "$STAGE/payload" "$STAGE/config-root"
awk '
    $0 == "__LABDASH_UPGRADE_PAYLOAD__" { payload=1; next }
    payload { print }
' "$0" | base64 -d > "$STAGE/payload.tar.gz" \
    || die "could not decode the embedded upgrade payload"
tar -tzf "$STAGE/payload.tar.gz" >/dev/null \
    || die "embedded upgrade payload is corrupt"
tar -xzf "$STAGE/payload.tar.gz" -C "$STAGE/payload"

FILES=(
    app.py
    templates/dashboard.html
    templates/login.html
    static/dashboard.js
    static/login.js
    static/power.js
    power_profile.py
    labdash-power-thermal-check.service
    labdash-power-thermal-check.timer
)
for file in "${FILES[@]}"; do
    [ -f "$STAGE/payload/$file" ] || die "upgrade payload is missing $file"
done
"$APP_DIR/venv/bin/python" -m py_compile "$STAGE/payload/app.py" "$STAGE/payload/power_profile.py" \
    || die "updated Python files failed syntax validation"

install -d -m 700 "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
BACKUP="$BACKUP_DIR/labdash-$(date -u +%Y%m%dT%H%M%SZ)-$$.tar.gz"
CONFIG_BACKUP="$BACKUP_DIR/labdash-config-$(date -u +%Y%m%dT%H%M%SZ)-$$.tar.gz"

CONFIG_PATHS=(
    usr/local/libexec/labdash-power-profile
    var/lib/labdash-power-profile
    etc/systemd/system/labdash-power-thermal-check.service
    etc/systemd/system/labdash-power-thermal-check.timer
    etc/tmpfiles.d/labdash-power-profile.conf
    "etc/systemd/system/$SERVICE.service.d/labdash-hardening.conf"
)
: > "$STAGE/config-absent"
for path in "${CONFIG_PATHS[@]}"; do
    if [ -e "/$path" ]; then
        cp -a --parents "/$path" "$STAGE/config-root"
    else
        printf '/%s\n' "$path" >> "$STAGE/config-absent"
    fi
done
tar -czf "$CONFIG_BACKUP" -C "$STAGE/config-root" .
chmod 600 "$CONFIG_BACKUP"

if systemctl is-enabled --quiet labdash-power-thermal-check.timer; then TIMER_WAS_ENABLED=1; fi
if systemctl is-active --quiet labdash-power-thermal-check.timer; then TIMER_WAS_ACTIVE=1; fi

printf 'Stopping %s and taking a consistent backup...\n' "$SERVICE"
systemctl stop "$SERVICE"
SERVICE_STOPPED=1
systemctl stop labdash-power-thermal-check.timer >/dev/null 2>&1 || true
systemctl stop labdash-power-thermal-check.service >/dev/null 2>&1 || true
tar -czf "$BACKUP" -C "$APP_DIR" app.py templates static instance \
    || die "could not create a complete application/data backup"
chmod 600 "$BACKUP"
BACKUP_READY=1

printf 'Installing bundled application files...\n'
install -o "$APP_USER" -g "$APP_GROUP" -m 0644 "$STAGE/payload/app.py" "$APP_DIR/app.py"
install -d -o "$APP_USER" -g "$APP_GROUP" "$APP_DIR/templates" "$APP_DIR/static"
for file in "${FILES[@]:1:5}"; do
    install -o "$APP_USER" -g "$APP_GROUP" -m 0644 "$STAGE/payload/$file" "$APP_DIR/$file"
done

printf 'Installing the restricted thermal monitor...\n'
install -D -o root -g root -m 0755 "$STAGE/payload/power_profile.py" \
    /usr/local/libexec/labdash-power-profile
install -d -o root -g root -m 0700 /var/lib/labdash-power-profile
install -o root -g root -m 0644 "$STAGE/payload/labdash-power-thermal-check.service" \
    /etc/systemd/system/labdash-power-thermal-check.service
install -o root -g root -m 0644 "$STAGE/payload/labdash-power-thermal-check.timer" \
    /etc/systemd/system/labdash-power-thermal-check.timer
printf 'd /run/labdash-power-profile 0730 root %s -\n' "$APP_USER" \
    > /etc/tmpfiles.d/labdash-power-profile.conf
chmod 0644 /etc/tmpfiles.d/labdash-power-profile.conf
systemd-tmpfiles --create /etc/tmpfiles.d/labdash-power-profile.conf
install -d -m 0755 "/etc/systemd/system/$SERVICE.service.d"
cat > "/etc/systemd/system/$SERVICE.service.d/labdash-hardening.conf" <<EOF
[Service]
ExecStart=
ExecStart=$APP_DIR/venv/bin/gunicorn --workers=1 --threads=4 --bind=127.0.0.1:$PORT app:app
Environment=POWER_PROFILE_ENABLED=1
ReadWritePaths=/run/labdash-power-profile
EOF

printf 'Restarting service and enabling thermal guard...\n'
systemctl daemon-reload
systemctl enable --now labdash-power-thermal-check.timer
systemctl start "$SERVICE"
for attempt in $(seq 1 20); do
    sleep 1
    if systemctl is-active --quiet "$SERVICE"; then
        SUCCESS=1
        SERVICE_STOPPED=0
        printf 'Upgrade complete. App/data backup: %s\nConfig backup: %s\n' "$BACKUP" "$CONFIG_BACKUP"
        exit 0
    fi
done

systemctl status --no-pager "$SERVICE" >&2 || true
die "service did not become active; rollback will restore the previous files"

__LABDASH_UPGRADE_PAYLOAD__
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
6lpdq2t1LX39Fy1K/RUAoAAA
