"""File locations. Read at call time (``paths.CREDENTIALS``), so tests can point them at a temp folder."""
import os

CREDENTIALS = os.path.expanduser("~/.aws/credentials")
CONFIG = os.path.expanduser("~/.aws/config")
LOG = os.path.expanduser("~/Library/Logs/accesskey-rotate.log")
APP_DIR = os.path.expanduser("~/Library/Application Support/AccessKeyRotate")
SETTINGS = os.path.join(APP_DIR, "settings.json")
LOCK = os.path.join(APP_DIR, "rotate.lock")
