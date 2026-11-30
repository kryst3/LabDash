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
for state_file in original-profile original-cpu-max-frequencies quiet-cpu-max-frequency; do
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
