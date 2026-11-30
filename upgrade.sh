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
        install -d "$STAGE/config-root/$(dirname "$path")"
        cp -a "/$path" "$STAGE/config-root/$path"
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
for file in "${FILES[@]:1:6}"; do
    install -o "$APP_USER" -g "$APP_GROUP" -m 0644 "$STAGE/payload/$file" "$APP_DIR/$file"
done

printf 'Installing the restricted thermal monitor...\n'
install -D -o root -g root -m 0755 "$STAGE/payload/power_profile.py" \
    /usr/local/libexec/labdash-power-profile
install -d -o root -g "$APP_GROUP" -m 0750 /var/lib/labdash-power-profile
chown root:"$APP_GROUP" /var/lib/labdash-power-profile
chmod 0750 /var/lib/labdash-power-profile
for state_file in original-profile original-cpu-max-frequencies; do
    if [ -f "/var/lib/labdash-power-profile/$state_file" ]; then
        chown "root:$APP_GROUP" "/var/lib/labdash-power-profile/$state_file"
        chmod 0640 "/var/lib/labdash-power-profile/$state_file"
    fi
done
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
