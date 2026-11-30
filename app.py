import os
import time
import platform
import psutil
import socket
import getpass
import logging
import json
import pathlib
import stat
import subprocess
from logging.handlers import RotatingFileHandler
from datetime import datetime, timezone
from urllib.parse import urlparse
from flask import Flask, render_template, request, url_for, redirect, jsonify, session
from flask_sqlalchemy import SQLAlchemy
from flask_login import LoginManager, UserMixin, login_user, logout_user, login_required, current_user
from flask_wtf.csrf import CSRFProtect
from flask_limiter import Limiter
from flask_limiter.util import get_remote_address
from werkzeug.security import generate_password_hash, check_password_hash

MAX_USERNAME_LENGTH = 250
MAX_PASSWORD_LENGTH = 1024

# flask init
app = Flask(__name__)
limiter = Limiter(
    get_remote_address,
    app=app,
    storage_uri=os.environ.get("RATELIMIT_STORAGE_URI", "memory://"),
)
app.config["SQLALCHEMY_DATABASE_URI"] = "sqlite:///db.sqlite"
app.config["SQLALCHEMY_TRACK_MODIFICATIONS"] = False
secret_key = os.environ.get("SECRET_KEY")
if not secret_key:
    raise RuntimeError("SECRET_KEY must be set to a non-empty secret.")
app.config["SECRET_KEY"] = secret_key
app.config["MAX_CONTENT_LENGTH"] = 16 * 1024
app.config["SESSION_COOKIE_HTTPONLY"] = True
app.config["SESSION_COOKIE_SAMESITE"] = "Lax"
app.config["SESSION_COOKIE_SECURE"] = os.environ.get("SESSION_COOKIE_SECURE") == "1"
db = SQLAlchemy(app)
CSRFProtect(app)
login_manager = LoginManager()
login_manager.init_app(app)
login_manager.login_view = "login"

if os.environ.get("TRUST_PROXY") == "1":
    from werkzeug.middleware.proxy_fix import ProxyFix
    app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1)

os.makedirs(app.instance_path, exist_ok=True)
sec = logging.getLogger("labdash.security")
sec.setLevel(logging.INFO)
_sec_handler = RotatingFileHandler(
    os.path.join(app.instance_path, "security.log"),
    maxBytes=1_000_000, backupCount=5,
)
_sec_handler.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(message)s"))
sec.addHandler(_sec_handler)

def who():
    ua = request.headers.get("User-Agent", "-")[:200]
    return f"ip={get_remote_address()} ua={ua!r}"

@app.after_request
def set_security_headers(response):
    response.headers.setdefault("X-Content-Type-Options", "nosniff")
    response.headers.setdefault("X-Frame-Options", "DENY")
    response.headers.setdefault("Referrer-Policy", "strict-origin-when-cross-origin")
    response.headers.setdefault("Permissions-Policy", "camera=(), microphone=(), geolocation=()")
    response.headers.setdefault(
        "Content-Security-Policy",
        "default-src 'self'; object-src 'none'; base-uri 'self'; "
        "frame-ancestors 'none'; form-action 'self'; img-src 'self' data:; "
        "style-src 'self' 'unsafe-inline'; script-src 'self'; media-src 'self'",
    )
    if request.endpoint in {"login", "dashboard", "power_profile"}:
        response.headers["Cache-Control"] = "no-store"
    if app.config["SESSION_COOKIE_SECURE"]:
        response.headers.setdefault("Strict-Transport-Security", "max-age=31536000")
    return response

class Users(UserMixin, db.Model):
    id = db.Column(db.Integer, primary_key=True)
    username = db.Column(db.String(250), unique=True, nullable=False)
    password = db.Column(db.String(250), nullable=False)

with app.app_context():
    db.create_all()

@login_manager.user_loader
def load_user(user_id):
    try:
        user_id = int(user_id)
    except (TypeError, ValueError):
        return None
    return db.session.get(Users, user_id)

# no register cus opsec or something
@app.route("/login", methods=["GET", "POST"])
@limiter.limit("5 per minute; 30 per hour", methods=["POST"])
def login():
    if request.method == "POST":
        username = request.form.get("username")
        password = request.form.get("password")

        if not username or not password:
            return render_template("login.html", error="Enter a username and password"), 400
        if len(username) > MAX_USERNAME_LENGTH or len(password) > MAX_PASSWORD_LENGTH:
            return render_template("login.html", error="Invalid username or password"), 400

        user = Users.query.filter_by(username=username).first()

        try:
            password_matches = user is not None and check_password_hash(user.password, password)
        except ValueError:
            sec.error(f"LOGIN_INVALID_PASSWORD_HASH user_id={user.id}")
            password_matches = False

        if password_matches:
            sec.info(f"LOGIN_OK user={username!r} {who()}")
            session.clear()
            login_user(user)
            session["login_sound"] = True
            return redirect(url_for("dashboard"))
        else:
            # never log the password itself
            sec.warning(f"LOGIN_FAIL user={(username or '')[:100]!r} {who()}")
            return render_template("login.html", error="Invalid username or password")
    return render_template("login.html")

@app.errorhandler(429)
def too_many_requests(e):
    sec.warning(f"RATE_LIMITED {who()} limit={e.description!r}")
    return render_template("login.html", error="Too many attempts. Try again later."), 429

@app.route("/logout", methods=["POST"])
@login_required
def logout():
    logout_user()
    return redirect(url_for("login"))

@app.route("/power-profile", methods=["GET", "POST"])
@login_required
@limiter.limit("12 per minute")
def power_profile():
    if os.environ.get("POWER_PROFILE_ENABLED") != "1":
        return jsonify(error="Power-profile controls are not enabled"), 404
    if current_user.username != os.environ.get("QUIET_MODE_USER", "diski"):
        return jsonify(error="Not authorized"), 403

    payload = request.get_json(silent=True) if request.method == "POST" else None
    payload = payload if isinstance(payload, dict) else {}
    action = payload.get("action", "status")
    if not isinstance(action, str) or action not in {"status", "quiet", "normal"}:
        return jsonify(error="Unsupported power-profile action"), 400

    if action != "status":
        request_value = action
        if action == "quiet" and "max_frequency_khz" in payload:
            maximum = payload["max_frequency_khz"]
            if type(maximum) is not int:
                return jsonify(error="CPU frequency cap must be an integer in kHz"), 400
            try:
                status_result = subprocess.run(
                    ["/usr/local/libexec/labdash-power-profile", "status"],
                    check=False,
                    capture_output=True,
                    text=True,
                    timeout=5,
                )
            except (OSError, subprocess.TimeoutExpired) as error:
                sec.error(f"POWER_PROFILE_HELPER_FAILED {type(error).__name__}")
                return jsonify(error="Power-profile helper is unavailable"), 503
            try:
                status_data = json.loads(status_result.stdout)
            except json.JSONDecodeError:
                sec.error(f"POWER_PROFILE_INVALID_RESPONSE exit={status_result.returncode}")
                return jsonify(error="Invalid response from power-profile helper"), 502
            if not isinstance(status_data, dict):
                sec.error(f"POWER_PROFILE_INVALID_RESPONSE exit={status_result.returncode}")
                return jsonify(error="Invalid response from power-profile helper"), 502
            supported = status_data.get("supported_max_frequencies_khz", [])
            if status_result.returncode or maximum not in supported:
                return jsonify(error="That CPU frequency cap is not supported"), 400
            request_value = f"quiet {maximum}"

        request_path = pathlib.Path("/run/labdash-power-profile/request")
        flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NONBLOCK
        if hasattr(os, "O_NOFOLLOW"):
            flags |= os.O_NOFOLLOW
        try:
            fd = os.open(request_path, flags, 0o620)
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                os.close(fd)
                return jsonify(error="Power-profile request channel is invalid"), 503
            with os.fdopen(fd, "w", encoding="ascii") as request_file:
                request_file.write(request_value)
        except OSError as error:
            sec.error(f"POWER_PROFILE_REQUEST_FAILED errno={error.errno}")
            return jsonify(error="Power-profile controls are unavailable"), 503
        sec.info(f"POWER_PROFILE_REQUEST user={current_user.username!r} action={action}")
        return jsonify(
            queued=True,
            message="Request queued; the thermal monitor will apply it shortly.",
        ), 202

    try:
        result = subprocess.run(
            ["/usr/local/libexec/labdash-power-profile", "status"],
            check=False,
            capture_output=True,
            text=True,
            timeout=5,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        sec.error(f"POWER_PROFILE_HELPER_FAILED {type(error).__name__}")
        return jsonify(error="Power-profile helper is unavailable"), 503

    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError:
        sec.error(f"POWER_PROFILE_INVALID_RESPONSE exit={result.returncode}")
        return jsonify(error="Invalid response from power-profile helper"), 502

    if result.returncode:
        return jsonify(data), 503
    return jsonify(data)

psutil.cpu_percent(interval=None, percpu=True)
GB = 1024 ** 3

def port_open(port, host="127.0.0.1"):
    with socket.socket() as s:
        s.settimeout(0.4)
        return s.connect_ex((host, port)) == 0
def snapshot():
    mem = psutil.virtual_memory()
    swap = psutil.swap_memory()
    cores = psutil.cpu_percent(interval=None, percpu=True)

    procs = []
    for p in psutil.process_iter(["pid", "name", "username", "cpu_percent", "memory_info"]):
        i = p.info 
        if i["memory_info"] is None:
            continue
        procs.append({
           "pid": i["pid"], "name": i["name"] or "?", "user": i["username"] or "?",
           "cpu": i["cpu_percent"] or 0.0,
           "mem": round(i["memory_info"].rss / 1024**2, 1),
        })
    procs.sort(key=lambda x: x["mem"], reverse=True)

    drives = []
    for part in psutil.disk_partitions(all=False):
        try:
            u = psutil.disk_usage(part.mountpoint)
        except (PermissionError, OSError):
            continue
        drives.append({
            "dev": part.device, "mount": part.mountpoint, "fs": part.fstype,
            "used": round(u.used / GB, 1), "total": round(u.total / GB, 1), "percent": u.percent,
        })
    return {
        "cpu": round(sum(cores) / len(cores), 1),
        "cores": cores,
        "ram": mem.percent, "ram_used": round(mem.used / GB, 2), "ram_total": round(mem.total / GB, 2),
        "swap": swap.percent, "swap_used": round(swap.used / GB, 2), "swap_total": round(swap.total / GB, 2),
        "uptime": int(time.time() - psutil.boot_time()),
        "load": [round(x, 2) for x in psutil.getloadavg()],
        "proc_count": len(procs),
        "procs": procs[:30],
        "drives": drives,
        "services": {"ssh": port_open(22), "http": port_open(80)},
    }
@app.route("/dashboard")
@login_required
def dashboard():
    if request.headers.get("X-Requested-With") == "fetch":
        return jsonify(snapshot())
    uname = platform.uname()
    return render_template(
        "dashboard.html",
        username=current_user.username,
        can_control_power=(
            os.environ.get("POWER_PROFILE_ENABLED") == "1"
            and current_user.username == os.environ.get("QUIET_MODE_USER", "diski")
        ),
        os_name=platform.system(),
        node_name=uname.node,
        release=uname.release,
        machine=uname.machine,
    )
 # NEEDS A FUCKING TEMPLATE FOLDER :`)
# folder has to be named templates NOT template
@app.cli.command("create-user")
def create_user():
    username = input("Username: ").strip()

    if not username or len(username) > MAX_USERNAME_LENGTH:
        raise RuntimeError(f"Username must be between 1 and {MAX_USERNAME_LENGTH} characters.")
    if Users.query.filter_by(username=username).first():
        raise RuntimeError("That username already exists.")

    password = getpass.getpass("Password: ")
    if not password or len(password) > MAX_PASSWORD_LENGTH:
        raise RuntimeError(f"Password must be between 1 and {MAX_PASSWORD_LENGTH} characters.")

    user = Users(
        username=username,
        password=generate_password_hash(password)
    )
    db.session.add(user)
    db.session.commit()
    print(f"Created user {username!r}.")

if __name__ == "__main__":
    app.run(host="127.0.0.1", port=5000, debug=False)