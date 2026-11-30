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
0tfP18/Xz9fPp37+G1I44c0A8AAA
