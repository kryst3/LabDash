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

It makes a backup in `/var/backups/labdash/` first. Keep the backup just in case something goes wrong

## Quiet mode

Set the login that can use it.

```bash
sudo env QUIET_MODE_USER=alice DEPLOY_MODE=systemd bash deploy.sh
```

The CPU limit goes back to normal if the temperature reaches 70°C.
