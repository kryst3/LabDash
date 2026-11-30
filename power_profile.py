#!/usr/bin/env python3
import glob
import json
import os
import re
import stat
import sys
from pathlib import Path

PROFILE_PATH = Path("/sys/firmware/acpi/platform_profile")
CHOICES_PATH = Path("/sys/firmware/acpi/platform_profile_choices")
CPUFREQ_ROOT = Path("/sys/devices/system/cpu/cpufreq")
STATE_DIR = Path("/var/lib/labdash-power-profile")
STATE_PATH = STATE_DIR / "original-profile"
CPU_STATE_PATH = STATE_DIR / "original-cpu-max-frequencies"
REQUEST_PATH = Path("/run/labdash-power-profile/request")
THERMAL_LIMIT_MILLIC = 70_000
QUIET_MAX_FREQ_KHZ = 1_400_000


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


def cpu_policies():
    policies = sorted(CPUFREQ_ROOT.glob("policy*/scaling_max_freq"))
    return [(path.parent, path) for path in policies]


def cpu_frequency_values():
    policies = cpu_policies()
    if not policies:
        return []
    values = []
    for policy, maximum_path in policies:
        maximum = int(maximum_path.read_text(encoding="ascii").strip())
        minimum = int((policy / "scaling_min_freq").read_text(encoding="ascii").strip())
        if maximum <= 0 or minimum <= 0 or minimum > maximum:
            raise RuntimeError(f"Invalid CPU frequency limits in {policy.name}.")
        values.append((policy.name, minimum, maximum))
    return values


def cpu_quiet_supported():
    values = cpu_frequency_values()
    return bool(values) and all(minimum <= QUIET_MAX_FREQ_KHZ for _, minimum, _ in values)


def write_profile(value):
    choices = profile_choices()
    if value not in choices:
        raise RuntimeError(f"Platform profile {value!r} is not supported.")
    PROFILE_PATH.write_text(value, encoding="ascii")


def cpu_state():
    try:
        state = json.loads(CPU_STATE_PATH.read_text(encoding="ascii"))
    except (OSError, json.JSONDecodeError) as error:
        raise RuntimeError("Saved CPU frequency limits are unreadable.") from error
    if not isinstance(state, dict) or not state:
        raise RuntimeError("Saved CPU frequency limits are invalid.")
    validated = {}
    for name, value in state.items():
        if not isinstance(name, str) or not re.fullmatch(r"policy[0-9]+", name):
            raise RuntimeError("Saved CPU frequency limits are invalid.")
        if type(value) is not int or value <= 0:
            raise RuntimeError("Saved CPU frequency limits are invalid.")
        validated[name] = value
    return validated


def save_cpu_state(values):
    save_state(CPU_STATE_PATH, json.dumps(values, separators=(",", ":")))


def save_state(path, value):
    STATE_DIR.mkdir(mode=0o750, parents=True, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o640)
    with os.fdopen(fd, "w", encoding="ascii") as state:
        os.fchown(state.fileno(), -1, STATE_DIR.stat().st_gid)
        os.fchmod(state.fileno(), 0o640)
        state.write(value)
        state.flush()
        os.fsync(state.fileno())


def apply_cpu_quiet():
    current = cpu_frequency_values()
    if not current:
        return False
    if not all(minimum <= QUIET_MAX_FREQ_KHZ for _, minimum, _ in current):
        return False
    if CPU_STATE_PATH.exists():
        cpu_state()
    else:
        save_cpu_state({name: maximum for name, _, maximum in current})

    try:
        paths = {path.parent.name: path for _, path in cpu_policies()}
        for name, minimum, maximum in current:
            cap = min(maximum, QUIET_MAX_FREQ_KHZ)
            if cap < minimum:
                raise RuntimeError(f"1.4 GHz is below the minimum CPU frequency for {name}.")
            paths[name].write_text(f"{cap}\n", encoding="ascii")
    except (OSError, KeyError):
        restore_cpu_frequencies()
        raise
    return True


def restore_cpu_frequencies():
    if not CPU_STATE_PATH.exists():
        return False
    saved = cpu_state()
    paths = {path.parent.name: path for _, path in cpu_policies()}
    for name, maximum in saved.items():
        path = paths.get(name)
        if path is None:
            raise RuntimeError(f"Cannot restore the saved frequency for missing {name}.")
        path.write_text(f"{maximum}\n", encoding="ascii")
    CPU_STATE_PATH.unlink()
    return True


def cpu_quiet_active():
    if not CPU_STATE_PATH.exists():
        return False
    values = cpu_frequency_values()
    return bool(values) and all(maximum <= QUIET_MAX_FREQ_KHZ for _, _, maximum in values)


def restore_original():
    restored = False
    if CPU_STATE_PATH.exists():
        restored = restore_cpu_frequencies() or restored
    if STATE_PATH.exists():
        original = STATE_PATH.read_text(encoding="ascii").strip()
        write_profile(original)
        STATE_PATH.unlink()
        restored = True
    return restored


def profile_quiet_supported():
    return (
        PROFILE_PATH.exists()
        and CHOICES_PATH.exists()
        and "low-power" in profile_choices()
        and normal_profile() is not None
    )


def thermal_guard():
    if STATE_PATH.exists():
        if not PROFILE_PATH.exists() or PROFILE_PATH.read_text(encoding="ascii").strip() != "low-power":
            STATE_PATH.unlink()
    if CPU_STATE_PATH.exists() and not cpu_quiet_active():
        CPU_STATE_PATH.unlink()
    if not STATE_PATH.exists() and not CPU_STATE_PATH.exists():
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
        if profile_quiet_supported():
            if not STATE_PATH.exists():
                original = PROFILE_PATH.read_text(encoding="ascii").strip()
                if original == "low-power":
                    original = normal_profile()
                    if original is None:
                        return
                save_state(STATE_PATH, original)
            try:
                write_profile("low-power")
            except OSError:
                restore_original()
                raise
        elif not apply_cpu_quiet():
            return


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
            process_request()
            thermal_guard()
            return

        try:
            temperature = current_temperature()
        except RuntimeError as error:
            emit({"available": False, "mode": "unavailable", "message": str(error)})

        if profile_quiet_supported():
            current = PROFILE_PATH.read_text(encoding="ascii").strip()
            mode = "quiet" if STATE_PATH.exists() and current == "low-power" else "normal"
            result(mode, temperature, "Fans remain under firmware thermal control.")

        if cpu_quiet_supported():
            mode = "quiet" if cpu_quiet_active() else "normal"
            result(
                mode,
                temperature,
                "CPU maximum is capped at 1.4 GHz; fans remain under firmware thermal control.",
            )

        emit({
            "available": False,
            "mode": "unavailable",
            "message": "This server exposes neither a reversible low-power profile nor controllable CPU frequency limits.",
        })
    except (OSError, RuntimeError, ValueError) as error:
        emit({"error": str(error)}, 1)


if __name__ == "__main__":
    main()
