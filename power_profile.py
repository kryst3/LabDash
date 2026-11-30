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
CPU_CAP_PATH = STATE_DIR / "quiet-cpu-max-frequency"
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


def supported_cpu_caps():
    policies = cpu_policies()
    if not policies:
        return []
    saved = cpu_state() if CPU_STATE_PATH.exists() else {}
    supported = None
    for policy, maximum_path in policies:
        name = policy.name
        minimum = int((policy / "scaling_min_freq").read_text(encoding="ascii").strip())
        maximum = saved.get(name, int(maximum_path.read_text(encoding="ascii").strip()))
        available_path = policy / "scaling_available_frequencies"
        if available_path.exists():
            frequencies = {
                int(value)
                for value in available_path.read_text(encoding="ascii").split()
                if value.isdecimal()
            }
        else:
            frequencies = {minimum, maximum}
        frequencies = {value for value in frequencies if minimum <= value <= maximum}
        supported = frequencies if supported is None else supported & frequencies
    return sorted(supported or [])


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


def apply_cpu_quiet(requested_maximum):
    current = cpu_frequency_values()
    if not current:
        return False
    if requested_maximum not in supported_cpu_caps():
        return False
    if CPU_STATE_PATH.exists():
        original = cpu_state()
    else:
        original = {name: maximum for name, _, maximum in current}
        save_cpu_state(original)
    if CPU_CAP_PATH.exists():
        CPU_CAP_PATH.write_text(f"{requested_maximum}\n", encoding="ascii")
    else:
        save_state(CPU_CAP_PATH, str(requested_maximum))

    try:
        paths = {path.parent.name: path for _, path in cpu_policies()}
        for name, minimum, _ in current:
            cap = min(original[name], requested_maximum)
            if cap < minimum:
                raise RuntimeError(f"Requested cap is below the minimum CPU frequency for {name}.")
            paths[name].write_text(f"{cap}\n", encoding="ascii")
    except (OSError, KeyError, RuntimeError):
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
    CPU_CAP_PATH.unlink(missing_ok=True)
    return True


def cpu_quiet_active():
    if not CPU_STATE_PATH.exists():
        return False
    values = cpu_frequency_values()
    if not values:
        return False
    requested = int(CPU_CAP_PATH.read_text(encoding="ascii").strip()) if CPU_CAP_PATH.exists() else QUIET_MAX_FREQ_KHZ
    return all(maximum <= requested for _, _, maximum in values)


def active_cpu_cap():
    if not CPU_STATE_PATH.exists():
        return None
    if CPU_CAP_PATH.exists():
        return int(CPU_CAP_PATH.read_text(encoding="ascii").strip())
    return QUIET_MAX_FREQ_KHZ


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
        CPU_CAP_PATH.unlink(missing_ok=True)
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
        if not stat.S_ISREG(file_stat.st_mode) or file_stat.st_size > 32:
            request = "invalid"
        else:
            request = os.read(fd, 33).decode("ascii").strip()
    except (OSError, UnicodeDecodeError):
        request = "invalid"
    finally:
        os.close(fd)
    REQUEST_PATH.unlink(missing_ok=True)
    return request


def process_request():
    request = read_request()
    if request is None:
        return
    if request == "invalid":
        print("Rejected malformed power-profile request.", file=sys.stderr)
        return
    parts = request.split()
    action = parts[0] if parts else ""
    if action == "normal":
        if len(parts) != 1:
            print("Rejected malformed power-profile request.", file=sys.stderr)
            return
        restore_original()
    elif action == "quiet":
        if len(parts) > 2 or (len(parts) == 2 and not parts[1].isdecimal()):
            print("Rejected malformed power-profile request.", file=sys.stderr)
            return
        temperature = current_temperature()
        if temperature >= THERMAL_LIMIT_MILLIC:
            restore_original()
            return
        if len(parts) == 2:
            requested_maximum = int(parts[1])
            if not apply_cpu_quiet(requested_maximum):
                print("Rejected unsupported CPU frequency cap.", file=sys.stderr)
        elif profile_quiet_supported():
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
        elif not apply_cpu_quiet(QUIET_MAX_FREQ_KHZ):
            return
    else:
        print("Rejected malformed power-profile request.", file=sys.stderr)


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
            profile_active = (
                STATE_PATH.exists()
                and PROFILE_PATH.exists()
                and PROFILE_PATH.read_text(encoding="ascii").strip() == "low-power"
            )
            emit({
                "available": False,
                "mode": "quiet" if cpu_quiet_active() or profile_active else "unavailable",
                "message": str(error),
            })

        cpu_caps = supported_cpu_caps()
        if cpu_caps:
            profile_active = (
                STATE_PATH.exists()
                and PROFILE_PATH.exists()
                and PROFILE_PATH.read_text(encoding="ascii").strip() == "low-power"
            )
            mode = "quiet" if cpu_quiet_active() or profile_active else "normal"
            result_data = {
                "available": True,
                "mode": mode,
                "control_type": "cpu",
                "supported_max_frequencies_khz": cpu_caps,
                "quiet_max_frequency_khz": active_cpu_cap(),
                "temperature_c": round(temperature / 1000, 1),
                "quiet_available": temperature < THERMAL_LIMIT_MILLIC,
                "message": "CPU maximum frequency is configurable; fans remain under firmware thermal control.",
            }
            emit(result_data)

        if profile_quiet_supported():
            current = PROFILE_PATH.read_text(encoding="ascii").strip()
            mode = "quiet" if STATE_PATH.exists() and current == "low-power" else "normal"
            result(mode, temperature, "Fans remain under firmware thermal control.")

        emit({
            "available": False,
            "mode": "unavailable",
            "message": "This server exposes neither a reversible low-power profile nor controllable CPU frequency limits.",
        })
    except (OSError, RuntimeError, ValueError) as error:
        emit({"error": str(error)}, 1)


if __name__ == "__main__":
    main()
