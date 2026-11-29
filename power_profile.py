#!/usr/bin/env python3
import glob
import json
import os
import stat
import sys
from pathlib import Path

PROFILE_PATH = Path("/sys/firmware/acpi/platform_profile")
CHOICES_PATH = Path("/sys/firmware/acpi/platform_profile_choices")
STATE_DIR = Path("/var/lib/labdash-power-profile")
STATE_PATH = STATE_DIR / "original-profile"
REQUEST_PATH = Path("/run/labdash-power-profile/request")
THERMAL_LIMIT_MILLIC = 70_000


def emit(data, status=0):
    print(json.dumps(data, separators=(",", ":")))
    raise SystemExit(status)


def profile_choices():
    return set(CHOICES_PATH.read_text(encoding="ascii").split())


def normal_profile():
    choices = profile_choices()
    for candidate in ("balanced", "balanced-performance", "performance"):
        if candidate in choices:
            return candidate
    return None


def temperature_readings():
    paths = glob.glob("/sys/class/thermal/thermal_zone*/temp")
    paths += glob.glob("/sys/class/hwmon/hwmon*/temp*_input")
    readings = []
    seen = set()
    for path in paths:
        if path in seen:
            continue
        seen.add(path)
        try:
            value = int(Path(path).read_text(encoding="ascii").strip())
        except (OSError, ValueError):
            continue
        if 0 < value <= 150_000:
            readings.append(value)
    if not readings:
        raise RuntimeError("No readable temperature sensors; power saving is disabled.")
    return readings


def current_temperature():
    return max(temperature_readings())


def write_profile(value):
    choices = profile_choices()
    if value not in choices:
        raise RuntimeError(f"Platform profile {value!r} is not supported.")
    PROFILE_PATH.write_text(value, encoding="ascii")


def restore_original():
    if not STATE_PATH.exists():
        return False
    original = STATE_PATH.read_text(encoding="ascii").strip()
    write_profile(original)
    STATE_PATH.unlink()
    return True


def thermal_guard():
    if not STATE_PATH.exists():
        return None
    if PROFILE_PATH.read_text(encoding="ascii").strip() != "low-power":
        STATE_PATH.unlink()
        return None
    try:
        temperature = current_temperature()
    except RuntimeError:
        restore_original()
        return None
    if temperature >= THERMAL_LIMIT_MILLIC:
        restore_original()
    return temperature


def read_request():
    flags = os.O_RDONLY | os.O_NONBLOCK
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    try:
        fd = os.open(REQUEST_PATH, flags)
    except FileNotFoundError:
        return None
    except OSError:
        REQUEST_PATH.unlink(missing_ok=True)
        return "invalid"
    try:
        file_stat = os.fstat(fd)
        if not stat.S_ISREG(file_stat.st_mode) or file_stat.st_size > 16:
            request = "invalid"
        else:
            request = os.read(fd, 17).decode("ascii").strip()
    except (OSError, UnicodeDecodeError):
        request = "invalid"
    finally:
        os.close(fd)
    REQUEST_PATH.unlink(missing_ok=True)
    return request


def process_request():
    action = read_request()
    if action is None:
        return
    if action == "invalid":
        print("Rejected malformed power-profile request.", file=sys.stderr)
        return
    if action == "normal":
        restore_original()
    elif action == "quiet":
        temperature = current_temperature()
        if temperature >= THERMAL_LIMIT_MILLIC:
            restore_original()
            return
        choices = profile_choices()
        if "low-power" not in choices:
            return
        if not STATE_PATH.exists():
            STATE_DIR.mkdir(mode=0o700, parents=True, exist_ok=True)
            original = PROFILE_PATH.read_text(encoding="ascii").strip()
            if original == "low-power":
                original = normal_profile()
                if original is None:
                    return
            fd = os.open(STATE_PATH, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "w", encoding="ascii") as state:
                state.write(original)
        try:
            write_profile("low-power")
        except OSError:
            restore_original()
            raise


def result(mode, temperature=None, message=None):
    data = {"available": True, "mode": mode}
    if temperature is not None:
        data["temperature_c"] = round(temperature / 1000, 1)
        data["quiet_available"] = temperature < THERMAL_LIMIT_MILLIC
    if message:
        data["message"] = message
    emit(data)


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in {"status", "thermal-check"}:
        emit({"error": "Unsupported power-profile operation."}, 2)

    action = sys.argv[1]
    try:
        if action == "thermal-check":
            if PROFILE_PATH.exists() and CHOICES_PATH.exists():
                process_request()
                thermal_guard()
            else:
                REQUEST_PATH.unlink(missing_ok=True)
            return

        if not PROFILE_PATH.exists() or not CHOICES_PATH.exists():
            emit({
                "available": False,
                "mode": "unavailable",
                "message": "This server does not expose a supported ACPI platform profile.",
            })

        if "low-power" not in profile_choices() or normal_profile() is None:
            emit({
                "available": False,
                "mode": "unavailable",
                "message": "This server does not support reversible low-power profile changes.",
            })
        try:
            temperature = current_temperature()
        except RuntimeError as error:
            emit({"available": False, "mode": "unavailable", "message": str(error)})
        current = PROFILE_PATH.read_text(encoding="ascii").strip()
        mode = "quiet" if STATE_PATH.exists() and current == "low-power" else "normal"
        result(mode, temperature, "Fans remain under firmware thermal control.")
    except (OSError, RuntimeError, ValueError) as error:
        emit({"error": str(error)}, 1)


if __name__ == "__main__":
    main()
