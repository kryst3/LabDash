# LabDash

A self-hosted homelab dashboard with a Windows 7-inspired look. View system
stats, processes, drives, and services in one place.

For an offline demo, open `templates/demo.html`.

If you want a live demo dont hesitate to DM me on the hack club slack @RobinOSS

## Features

- Windows 7 look built with[7.css](https://khang-nd.github.io/7.css/)
- Login with hashed passwords using the werkzeug plugin
- Performance tab powered by [psutil](https://psutil.io/)
- Processes tab also powered by [psutil](https://psutil.io/)
- Drives tab: mounted partitions with filesystems
- Services tab
- Host info: hostname, OS, kernel, uptime and load average powered by uname
- Auto-refreshes every 2 seconds

## Setup

Requires Python 3.10+

```bash
git clone https://github.com/kryst3/labdash.git
cd labdash
python -m venv venv
source venv/bin/activate
pip install -r requirements.txt
```
Before running you need a SECRET_KEY

```bash
python -c "import secrets; print(secrets.token_hex(32))"
export SECRET_KEY=paste-it-here
```

### Create a user

There is no registration page. Create accounts from the command line:

```bash
flask --app app create-user
```

You'll be prompted for a username and password. The database is created
automatically at `instance/db.sqlite`.

### Run

```bash
python app.py
```


Then open http://localhost:5000 and sign in. The development server binds to
`127.0.0.1:5000` by default, so it is not exposed to the LAN.

For anything public, run it behind a real server and HTTPS instead of Flask's
dev server, for example:

```bash
gunicorn -w 1 -b 127.0.0.1:5000 app:app
```

### Run with Docker Compose

Create a persistent application secret, then build and start LabDash:

```bash
umask 077
{
  printf 'SECRET_KEY=%s\n' "$(openssl rand -hex 32)"
  printf 'DOMAIN=%s\n' 'dash.example.com'
} > .env
docker compose up --build -d
```

Point the domain's DNS record at this server and allow inbound TCP ports 80 and
443 (and UDP 443 for HTTP/3). Caddy obtains and renews the HTTPS certificate.
The Flask port and Redis are not published to the host; login rate limits are
stored in the internal Redis service. Dependency versions are pinned in
`requirements.txt`.

Create the first login account inside the running container:

```bash
docker compose exec app flask --app app create-user
```

Open `https://dash.example.com` and sign in. Compose persists the SQLite
database and security log in the `labdash-data` volume and Caddy's certificate
state in its own volumes. Keep `.env` private; it contains the session-signing
key and domain configuration. The application and Redis containers drop Linux
capabilities, run with read-only root filesystems, and are not directly exposed
to the host network.

### Upgrade an offline systemd installation

The standalone `upgrade.sh` file contains the app update, so the server does
not need internet access or Git. Copy that one file to the server from your
computer, then run it over SSH:

```bash
scp upgrade.sh your-user@your-server:/tmp/labdash-upgrade.sh
ssh your-user@your-server
sudo bash /tmp/labdash-upgrade.sh
```

The standalone bundle also installs the current `deploy.sh` installer.

By default, the updater targets `/opt/labdash`, service user `labdash`,
systemd unit `labdash`, and port `5000`. For a custom install, set `APP_DIR`,
`APP_USER`, `SERVICE`, and `PORT` when running it, for example:

```bash
sudo env APP_DIR=/srv/labdash APP_USER=labdash SERVICE=labdash PORT=5000 \
  bash /tmp/labdash-upgrade.sh
```

It stops the service, saves the current app files
and `instance` data under `/var/backups/labdash/`, installs the bundled app
and deployment script, and starts the service. If startup fails, it restores
the prior app files and attempts to restart the old version. It does not
replace the virtual environment or install packages, so the server must
already have the app's Python dependencies. It also installs the restricted
thermal monitor, enables the dashboard controls, and binds Gunicorn to
localhost; use the existing reverse proxy or SSH port forwarding. Keep the
backup until you've confirmed the updated app works.

For systemd deployment, `deploy.sh` asks which LabDash login can control
quiet mode (default `diski`). Enter the exact LabDash username; it does not
need to be a Linux account. For unattended installs, set `QUIET_MODE_USER`,
for example:

```bash
sudo env QUIET_MODE_USER=alice DEPLOY_MODE=systemd bash deploy.sh
```

The dashboard offers a dropdown of CPU frequency caps exposed by every CPU
policy; the original maximums are restored when quiet mode is disabled or its
thermal guard trips.

The systemd deployment enables quiet-mode control only for the configured
quiet-mode account. If CPU frequency caps are exposed, the dashboard applies
the selected supported maximum to every CPU policy; otherwise it uses the
hardware-supported ACPI `low-power` profile. CPU maximum frequencies are saved
and restored when quiet mode is disabled. The thermal monitor also restores the
prior setting when a readable temperature sensor reaches 70°C (or temperature
readings are lost), and runs every 15 seconds. It never writes fan controls;
firmware continues to manage its normal fan curve and cooling. Quiet mode is
unavailable if neither control method nor readable temperature sensors are
available. Docker deployments do not enable host power-profile controls.

For systemd installs without a configured domain, LabDash binds only to
127.0.0.1. Use SSH port forwarding rather than exposing the unencrypted login
page directly to the network.

### Migrate a systemd installation to Docker Compose

The migration script expects the current Compose files in `/opt/labdash` by
default and an active `labdash` systemd service. It requires Docker Engine and
Compose, a domain pointing at this server, and internet access while Docker
builds the image and Caddy obtains its certificate. It preserves the systemd
`SECRET_KEY`, backs up the app's `instance` data, and copies regular files into
the Compose `labdash-data` volume. The old systemd service and Caddy
configuration are disabled only after the Compose app and Caddy are running;
their unit files and the migration backups remain available for rollback.

```bash
sudo bash /opt/labdash/convert-systemd-to-docker.sh
```

For a non-default installation, set `APP_DIR`, `APP_USER`, `SERVICE`, `ENV_FILE`,
`DOMAIN`, and `PROJECT_NAME` in the environment. The script prints rollback
instructions when it finishes. Verify the public HTTPS site and sign-in before
removing backups. Docker mode does not support host quiet-mode controls; the
migration restores the saved normal power profile and disables the old thermal
timer.

### Deploy with the interactive script

From the project directory, run:

```bash
sudo bash deploy.sh
```

Choose either a systemd service (with optional Caddy-managed HTTPS for a domain)
or Docker Compose from the menu. The Docker option needs a public domain and can
create the first login account. It requires Docker Engine and the Docker Compose
plugin to be installed; it does not install Docker for you.