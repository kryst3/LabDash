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
DEPLOY_SCRIPT_WAS_PRESENT=0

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
            if [ "$DEPLOY_SCRIPT_WAS_PRESENT" -eq 0 ]; then
                rm -f "$APP_DIR/deploy.sh"
            fi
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
    deploy.sh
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
APP_BACKUP_PATHS=(app.py templates static instance)
if [ -f "$APP_DIR/deploy.sh" ]; then
    DEPLOY_SCRIPT_WAS_PRESENT=1
    APP_BACKUP_PATHS+=(deploy.sh)
fi
tar -czf "$BACKUP" -C "$APP_DIR" "${APP_BACKUP_PATHS[@]}" \
    || die "could not create a complete application/data backup"
chmod 600 "$BACKUP"
BACKUP_READY=1

printf 'Installing bundled application files...\n'
install -o "$APP_USER" -g "$APP_GROUP" -m 0644 "$STAGE/payload/app.py" "$APP_DIR/app.py"
install -d -o "$APP_USER" -g "$APP_GROUP" "$APP_DIR/templates" "$APP_DIR/static"
for file in "${FILES[@]:1:5}"; do
    install -o "$APP_USER" -g "$APP_GROUP" -m 0644 "$STAGE/payload/$file" "$APP_DIR/$file"
done
install -o root -g root -m 0755 "$STAGE/payload/deploy.sh" "$APP_DIR/deploy.sh"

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
