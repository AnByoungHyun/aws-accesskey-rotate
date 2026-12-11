"""settings.json: {"version": 1, "check_time": "HH:MM", "profiles": {name: {"auto": bool, "period_days": int}}}."""
import json
import os
import tempfile

from . import paths, rules


def load():
    try:
        with open(paths.SETTINGS, encoding="utf-8") as f:
            data = json.load(f)
    except FileNotFoundError:
        data = {}
    data.setdefault("version", 1)
    data.setdefault("profiles", {})
    return data


def profile(settings, name):
    """A profile's settings; missing or wrong values fall back to auto off, 30 days (requirement 3.3)."""
    entry = settings["profiles"].get(name, {})
    period = entry.get("period_days")
    return {"auto": bool(entry.get("auto", False)),
            "period_days": period if period in rules.PERIODS else rules.DEFAULT_PERIOD}


def check_time(settings):
    value = settings.get("check_time")
    return value if isinstance(value, str) and rules.CHECK_TIME_RE.match(value) else rules.DEFAULT_CHECK_TIME


def save(settings):
    os.makedirs(paths.APP_DIR, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=paths.APP_DIR, prefix=".settings.")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(settings, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp, paths.SETTINGS)
