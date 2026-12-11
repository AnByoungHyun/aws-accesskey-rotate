"""Only one rotation at a time (app and launchd share the credentials file, requirement 5.9)."""
import fcntl
import os

from . import paths


class Lock:
    """``with Lock() as locked:`` - locked is False when another run holds the lock (no waiting)."""

    def __enter__(self):
        os.makedirs(paths.APP_DIR, exist_ok=True)
        self.f = open(paths.LOCK, "w")
        try:
            fcntl.flock(self.f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            self.f.close()
            return False
        return True

    def __exit__(self, *exc):
        if not self.f.closed:
            fcntl.flock(self.f, fcntl.LOCK_UN)
            self.f.close()
