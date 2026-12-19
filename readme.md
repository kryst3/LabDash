# LabDash

LabDash is a little self-hosted dashboard styled after Windows 7 Task Manager.
I made it to get a quick look at what's going on with a homelab machine: CPU
and memory use, processes, mounted disks and a couple of basic network checks.

## the zine

Click the cover to read Issue 01 as a PDF:

<p align="center">
  <a href="./zine.pdf">
    <img src="./zine.png" alt="Cover of the LabDash zine, Issue 01" width="720">
  </a>
</p>

## What it shows

- **Performance:** overall and per-core CPU use, RAM and swap, uptime, and load
  averages.
- **Processes:** the 30 processes using the most memory, with their PID, user,
  CPU use, and memory use.
- **Drives:** mounted filesystems and their used and total space.
- **Services:** whether TCP ports 22 (SSH) and 80 (HTTP) accept a local
  connection. These are port checks, not checks of systemd service state.
- **Refresh:** live dashboard data updates every two seconds.

It only reads the machine it's running on, so it's not a multi-host monitoring
system. Login accounts are made from the command line; there's no public signup
page.

## Try the demo

Open [`templates/demo.html`](./templates/demo.html) in a browser for a quick
look around. its just a mock-up; the numbers are made up in the browser and
don't come from your computer.

## Run from source

You'll need Python 3.10 or newer. From the project directory:

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
export SECRET_KEY="$(python -c 'import secrets; print(secrets.token_hex(32))')"
flask --app app create-user
python app.py
```

Pick a username and password when prompted, then open
<http://127.0.0.1:5000>. The development server listens on localhost only. Keep
the same `SECRET_KEY` when restarting if you want existing login sessions to
remain valid. The command above only sets it for the current shell, so if you
open a new one you'll need to set the same value again.

The SQLite database and security log live under `instance/`. Keep that folder
private, it contains password hashes and login activity so dont share it.

## Install on a server

For a systemd install, run the installer from the project directory:

```bash
sudo bash deploy.sh
```

Choose systemd when prompted. If you don't have a domain, LabDash stays bound to
localhost; connect from your computer with an SSH tunnel:

```bash
ssh -L 5000:127.0.0.1:5000 user@your-server
```

Then open <http://127.0.0.1:5000> on your computer. For HTTPS, enter a domain
during setup. The installer sets up Caddy as a reverse proxy. DNS needs to
point at your server and ports 80 and 443 need to be reachable from the
internet.

## Run with Docker Compose

With Docker Compose, the app runs behind Caddy which gets a HTTPS certificate
for your domain. Put the domain and a secret in `.env`:

```bash
umask 077
{
  printf 'SECRET_KEY=%s\n' "$(openssl rand -hex 32)"
  printf 'DOMAIN=%s\n' 'dash.example.com'
} > .env
docker compose up --build -d
docker compose exec app flask --app app create-user
```

Point `dash.example.com` at the server before starting. Compose publishes
ports 80 and 443 (TCP), plus UDP 443 for HTTP/3; only use this setup if those
web ports are supposed to be reachable on your network. The database and
security log are kept in a Docker volume. Keep `.env` private:
it contains the key used to sign login sessions.

## Quiet mode

The systemd install also has optional quiet-mode controls for one dashboard
account. On supported hardware it can request a low-power profile or cap CPU
frequency. A timer checks the temperature every 15 seconds and restores normal
settings at 70°C. Not every machine support these controls. Set
`QUIET_MODE_USER` during install to pick which account gets them:

```bash
sudo env QUIET_MODE_USER=alice DEPLOY_MODE=systemd bash deploy.sh
```

## Upgrade a systemd install

For systemd installs, `upgrade.sh` has the app update bundled into it. Copy it
to the server and run it there:

```bash
scp upgrade.sh user@your-server:/tmp/labdash-upgrade.sh
ssh user@your-server 'sudo bash /tmp/labdash-upgrade.sh'
```

It assumes the install is in `/opt/labdash` and makes backups under
`/var/backups/labdash/` first. If you installed it somewhere else, set
`APP_DIR` when you run the script.
