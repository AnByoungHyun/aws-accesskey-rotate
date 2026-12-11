"""~/.aws/credentials: read key profiles, change two lines of one profile, keep everything else (SEC-05)."""
from . import fileio, paths
from .fileio import is_header, is_setting


def read_sections():
    """{profile: {key: value}} for every [section] in file order."""
    sections, current = {}, None
    for line in fileio.read_lines(paths.CREDENTIALS)[0]:
        s = line.strip()
        if is_header(s):
            current = sections.setdefault(s[1:-1].strip(), {})
        elif current is not None and is_setting(s):
            k, v = s.split("=", 1)
            current[k.strip()] = v.strip()
    return sections


def read_section(profile):
    return read_sections().get(profile, {})


def key_profiles():
    """Names of the sections that hold an access key, in file order."""
    return [name for name, keys in read_sections().items() if keys.get("aws_access_key_id")]


def write_section(profile, key_id, secret):
    """Replace only the two key lines of [profile]; the file is written as 600."""
    out, inside, done = [], False, set()
    lines, _ = fileio.read_lines(paths.CREDENTIALS)
    for line in lines:
        s = line.strip()
        if is_header(s):
            inside = s[1:-1].strip() == profile
        elif inside and is_setting(s):
            k = s.split("=", 1)[0].strip()
            if k == "aws_access_key_id":
                line, _ = f"aws_access_key_id = {key_id}\n", done.add(k)
            elif k == "aws_secret_access_key":
                line, _ = f"aws_secret_access_key = {secret}\n", done.add(k)
        out.append(line)
    if done != {"aws_access_key_id", "aws_secret_access_key"}:
        raise RuntimeError(f"{paths.CREDENTIALS}의 [{profile}]에 키 두 줄이 없습니다. 파일을 바꾸지 않았습니다.")
    fileio.write_atomic(paths.CREDENTIALS, out, 0o600)


def append_section(profile, key_id, secret):
    """Add a [profile] section with the two key lines at the end of the file (requirement 9.7)."""
    lines, _ = fileio.read_lines(paths.CREDENTIALS)
    if lines and not lines[-1].endswith("\n"):
        lines[-1] += "\n"
    if lines and lines[-1].strip():
        lines.append("\n")
    lines += [f"[{profile}]\n", f"aws_access_key_id = {key_id}\n", f"aws_secret_access_key = {secret}\n"]
    fileio.write_atomic(paths.CREDENTIALS, lines, 0o600)


def rename_section(old, new):
    """Rename only the [old] section header (requirement 10.5)."""
    lines, _ = fileio.read_lines(paths.CREDENTIALS)
    out = [f"[{new}]\n" if l.strip() == f"[{old}]" else l for l in lines]
    if out != lines:
        fileio.write_atomic(paths.CREDENTIALS, out, 0o600)  # the credentials file is always 600 (SEC-05)


def remove_section(profile):
    """Delete the whole [profile] section (requirement 11.8). No backup of the secret."""
    lines, _ = fileio.read_lines(paths.CREDENTIALS)
    out, inside = [], False
    for line in lines:
        s = line.strip()
        if is_header(s):
            inside = s[1:-1].strip() == profile
        if not inside:
            out.append(line)
    while out and not out[-1].strip():  # no trailing blank lines left behind
        out.pop()
    fileio.write_atomic(paths.CREDENTIALS, out, 0o600)
