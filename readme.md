# LabDash

A homelab dashboard with a Windows 7 look. Shows stats, processes, drives and services.

Try the demo by opening `templates/demo.html`.

## Setup

You need Python 3.10 or newer.

```bash
git clone https://github.com/kryst3/labdash.git
cd labdash
python -m venv venv
source venv/bin/activate
pip install -r requirements.txt
```

Make a secret key first.

```bash
python -c "import secrets; print(secrets.token_hex(32))"
export SECRET_KEY=paste-it-here
```

Create a user.

```bash
flask --app app create-user
```

Run it.

```bash
python app.py
```

Open http://localhost:5000 and sign in.

## Docker

```bash
umask 077
{
  printf 'SECRET_KEY=%s\n' "$(openssl rand -hex 32)"
  printf 'DOMAIN=%s\n' 'dash.example.com'
} > .env
docker compose up --build -d
docker compose exec app flask --app app create-user
```

Point your DNS at the server and open ports 80 and 443. Caddy handles HTTPS.

## Upgrade

```bash
sudo bash /tmp/labdash-upgrade.sh
```

It makes a backup in `/var/backups/labdash/` first. Keep the backup until the update works.

## Quiet mode

Set the login that can use it.

```bash
sudo env QUIET_MODE_USER=alice DEPLOY_MODE=systemd bash deploy.sh
```

The CPU limit goes back to normal if the temperature reaches 70°C.# LabDash

A homelab dashboard with a Windows 7 look. Shows stats, processes, drives and services.

Try the demo by opening `templates/demo.html`.

## Setup

You need Python 3.10 or newer.

```bash
git clone https://github.com/kryst3/labdash.git
cd labdash
python -m venv venv
source venv/bin/activate
pip install -r requirements.txt
```

Make a secret key first.

```bash
python -c "import secrets; print(secrets.token_hex(32))"
export SECRET_KEY=paste-it-here
```

Create a user.

```bash
flask --app app create-user
```

Run it.

```bash
python app.py
```

Open http://localhost:5000 and sign in.

## Docker

```bash
umask 077
{
  printf 'SECRET_KEY=%s\n' "$(openssl rand -hex 32)"
  printf 'DOMAIN=%s\n' 'dash.example.com'
} > .env
docker compose up --build -d
docker compose exec app flask --app app create-user
```

Point your DNS at the server and open ports 80 and 443. Caddy handles HTTPS.

## Upgrade

```bash
sudo bash /tmp/labdash-upgrade.sh
```

It makes a backup in `/var/backups/labdash/` first. Keep the backup until the update works.

## Quiet mode

Set the login that can use it.

```bash
sudo env QUIET_MODE_USER=alice DEPLOY_MODE=systemd bash deploy.sh
```

The CPU limit goes back to normal if the temperature reaches 70°C.# LabDash

A homelab dashboard with a Windows 7 look. Shows stats, processes, drives and services.

Try the demo by opening `templates/demo.html`.

## Setup

You need Python 3.10 or newer.

```bash
git clone https://github.com/kryst3/labdash.git
cd labdash
python -m venv venv
source venv/bin/activate
pip install -r requirements.txt
```

Make a secret key first.

```bash
python -c "import secrets; print(secrets.token_hex(32))"
export SECRET_KEY=paste-it-here
```

Create a user.

```bash
flask --app app create-user
```

Run it.

```bash
python app.py
```

Open http://localhost:5000 and sign in.

## Docker

```bash
umask 077
{
  printf 'SECRET_KEY=%s\n' "$(openssl rand -hex 32)"
  printf 'DOMAIN=%s\n' 'dash.example.com'
} > .env
docker compose up --build -d
docker compose exec app flask --app app create-user
```

Point your DNS at the server and open ports 80 and 443. Caddy handles HTTPS.

## Upgrade

```bash
sudo bash /tmp/labdash-upgrade.sh
```

It makes a backup in `/var/backups/labdash/` first. Keep the backup until the update works.

## Quiet mode

Set the login that can use it.

```bash
sudo env QUIET_MODE_USER=alice DEPLOY_MODE=systemd bash deploy.sh
```

The CPU limit goes back to normal if the temperature reaches 70°C.# LabDash

A self-hosted homelab dashboard with a Windows 7 look. See system stats, processes, drives and services on one page.

Try the offline version by opening `templates/demo.html`.

Want a live demo? DM me on Hack Club Slack. I'm @RobinOSS.

## Features

Windows 7 style built with 7.css. Login with hashed passwords. Performance and Processes tabs powered by psutil. Drives tab with mounted partitions. Services tab. Host info like hostname, kernel, uptime and load. Refreshes every 2 seconds.

## Setup

You need Python 3.10 or newer.

```bash
git clone https://github.com/kryst3/labdash.git
cd labdash
python -m venv venv
source venv/bin/activate
pip install -r requirements.txt
```

Generate a secret key before you run it.

```bash
python -c "import secrets; print(secrets.token_hex(32))"
export SECRET_KEY=paste-it-here
```

### Create a user

There is no sign-up page. Make accounts from the terminal.

```bash
flask --app app create-user
```

The database gets created automatically at `instance/db.sqlite`.

### Run

```bash
python app.py
```

Open http://localhost:5000 and sign in. It only listens on 127.0.0.1, so your LAN can't reach it.

For public use, run it behind a real server with HTTPS.

```bash
gunicorn -w 1 -b 127.0.0.1:5000 app:app
```

### Docker Compose

Create your secrets file and start it.

```bash
umask 077
{
  printf 'SECRET_KEY=%s\n' "$(openssl rand -hex 32)"
  printf 'DOMAIN=%s\n' 'dash.example.com'
} > .env
docker compose up --build -d
```

Point your DNS at the server and open ports 80, 443 and UDP 443. Caddy handles the certificate.

Create the first user inside the container.

```bash
docker compose exec app flask --app app create-user
```

Keep `.env` private. The data lives in the `labdash-data` volume.

### Upgrade a systemd install

The upgrade file has everything included, so the server doesn't need internet.

```bash
scp upgrade.sh your-user@your-server:/tmp/labdash-upgrade.sh
ssh your-user@your-server
sudo bash /tmp/labdash-upgrade.sh
```

It backs up your app and data to `/var/backups/labdash/` first. If the start fails, it restores the old version. It doesn't install Python packages, so make sure those are already there.

Keep the backup until the update works.

To change the defaults, set the variables first.

```bash
sudo env APP_DIR=/srv/labdash APP_USER=labdash SERVICE=labdash PORT=5000 \
  bash /tmp/labdash-upgrade.sh
```

### Quiet mode

Quiet mode lowers the CPU frequency cap from the dashboard. The default user is `diski`. Enter your exact LabDash login. It doesn't have to be a Linux account.

```bash
sudo env QUIET_MODE_USER=alice DEPLOY_MODE=systemd bash deploy.sh
```

If the CPU temperature hits 70°C, or the sensor stops responding, the old settings come back. Fan control is never touched.

Quiet mode won't work without a power control or a temperature sensor. Docker installs don't get it.

### Migrate to Docker

You need Docker and a domain. The script keeps your secret key and copies your data.

```bash
sudo bash /opt/labdash/convert-systemd-to-docker.sh
```

The old service only shuts off after the new containers run. Check the site before you delete any backups.

### Interactive install

```bash
sudo bash deploy.sh
```

Pick systemd or Docker from the menu. Docker needs a public domain and Docker already installed.
