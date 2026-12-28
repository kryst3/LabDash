# NOTE FOR REVIEWERS
## I WROTE THIS MYSELF BUT I HAD COPILOT COMMIT IT OR SOMETHING BECAUSE IT DIDNT WORK ON CODE-OSS 


# LabDash

Labdash is a self-hosted dashboard with a frutiger aero style.
It shows CPU and memory use, active processes (limited to 30 processes), disk space

### Zine 
<p align="center">
  <a>
    <img src="./zine.png" alt="LabDash HC Embassy Zine" width="720">
  </a>
</p>

## What it shows
- **Performance and Usage** CPU, RAM and swap usage with uptime and load for each core
- **Processes** 30 processes using the most memory, with their PID, user, CPU usage and memory usage
- **Drives** mounted filesystems and their total and used space
- **Refresh** dashboard data refreshes every two seconds

## Demo
The demo is located in [`templates/demo.html`](./templates/demo.html)
It shows fake data that are generated randomly
It only serves as an example of how the program works.

# Setup

## Run from source

You need python 3.10 or newer to run this project.
To run from source run this in the project directory
```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
export SECRET_KEY="$(python -c 'import secrets; print(secrets.token_hex(32))')"
flask --app app create-user
python app.py
```

Enter a username and password when it prompts.
Then open **http://127.0.0.1:5000** and log in
Keep the same **SECRET_KEY** when restarting if you want existing login sessions to remain valid.
The command above only sets it for the current shell, so if you open a new one you'll need to set the same value again.

The SQLITE database and login/misuse log are in **instance/** Keep this folder private because it has password hashes and login activity.

### How the security log works.
The security log contains every log in including timeouts and failed logins.
It captures the attempted username the user attempted to log in as and the IP Adress and the Web Browser UserAgent

## Install on a server **Recommended**

To install on a systemd server, run the installer in the project directory

```bash
sudo bash deploy.sh
```

Choose systemd when prompted, if you dont have a domain LabDash will stay on localhost, you can port forward LabDash using your router to have it publicly available from your IP.
connect from your computer with an SSH tunnel:

```bash
ssh -L 5000:127.0.0.1:5000 user@your-server
```

Then open **http://127.0.0.1:5000** on your computer. For HTTPS, enter a domain during setup. The installer sets up Caddy as a reverse proxy. DNS needs to point at your server and ports 80 and 443 need to be reachable from the internet.

## Run with Docker Compose

With Docker Compose, the app runs behind Caddy which gets a HTTPS certificate
for your domain. Put the domain and a secret in **.env**:

```bash
umask 077
{
  printf 'SECRET_KEY=%s\n' "$(openssl rand -hex 32)"
  printf 'DOMAIN=%s\n' 'dash.example.com'
} > .env
docker compose up --build -d
docker compose exec app flask --app app create-user
```

Point **dash.example.com** at the server before starting. Compose publishes
ports 80 and 443 (TCP), plus UDP 443 for HTTP/3; only use this setup if those
web ports are supposed to be reachable on your network. The database and
security log are kept in a Docker volume. Keep **.env** private:
it contains the key used to sign login sessions.

## Upgrade a systemd install

For systemd installs, **upgrade.sh** has the app update bundled into it. Copy it
to the server and run it there:

```bash
scp upgrade.sh user@your-server:/tmp/labdash-upgrade.sh
ssh user@your-server 'sudo bash /tmp/labdash-upgrade.sh'
```

It assumes the install is in **/opt/labdash** and makes backups under
**/var/backups/labdash/** first. If you installed it somewhere else, set
**APP_DIR** when you run the script.
