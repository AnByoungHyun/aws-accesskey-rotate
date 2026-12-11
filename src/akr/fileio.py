"""Atomic file writes: a temp file in the same folder, then os.replace (never a half-written file)."""
import os
import tempfile


def write_atomic(path, lines, mode):
    folder = os.path.dirname(path)
    os.makedirs(folder, mode=0o700, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=folder, prefix="." + os.path.basename(path) + ".")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.writelines(lines)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def read_lines(path):
    """(lines, file mode); a missing file is ([], 0o600)."""
    if not os.path.exists(path):
        return [], 0o600
    with open(path, encoding="utf-8") as f:
        return f.readlines(), os.stat(path).st_mode & 0o777


def is_header(stripped):
    return stripped.startswith("[") and stripped.endswith("]")


def is_setting(stripped):
    return "=" in stripped and not stripped.startswith(("#", ";"))
