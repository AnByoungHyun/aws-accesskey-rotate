"""Log lines (stdout, flushed for the app, and the log file) and macOS notifications."""
import os
import subprocess
from datetime import datetime

from . import paths


def log(msg, profile=None):
    stamp = datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S")
    line = f"{stamp} [{profile}] {msg}" if profile else f"{stamp} {msg}"
    print(line, flush=True)  # flushed so the app can show progress line by line
    os.makedirs(os.path.dirname(paths.LOG), exist_ok=True)
    with open(paths.LOG, "a", encoding="utf-8") as f:
        f.write(line + "\n")


def notify(title, text):
    """macOS notification (best effort)."""
    subprocess.run(["osascript", "-e", f'display notification "{text}" with title "{title}"'], capture_output=True)
