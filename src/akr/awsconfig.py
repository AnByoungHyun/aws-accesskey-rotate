"""~/.aws/config: [default] and [profile X] sections. Comments, other sections and the file mode stay (SEC-13)."""
from . import fileio, paths
from .fileio import is_header, is_setting


def section_name(header):
    """"[profile x]" -> "x", "[default]" -> "default", other sections (sso-session ...) -> None."""
    h = header.strip()[1:-1].strip()
    if h == "default":
        return "default"
    return h[len("profile "):].strip() if h.startswith("profile ") else None


def header(profile):
    return "[default]" if profile == "default" else f"[profile {profile}]"


def read_config():
    """{profile: {key: value}} of the config file."""
    out, current = {}, None
    for line in fileio.read_lines(paths.CONFIG)[0]:
        s = line.strip()
        if is_header(s):
            name = section_name(s)
            current = out.setdefault(name, {}) if name is not None else None
        elif current is not None and is_setting(s):
            k, v = s.split("=", 1)
            current[k.strip()] = v.strip()
    return out


def references(profile):
    """Profiles that use this one as source_profile."""
    return [n for n, c in read_config().items() if c.get("source_profile") == profile]


def edit(profile, values=None, rename=None):
    """Change the config file line by line (requirement 10.3, 10.5): set or delete (None) keys of one section,
    rename its header and every "source_profile = profile" line. Returns how many source_profile lines changed."""
    lines, mode = fileio.read_lines(paths.CONFIG)
    pending = dict(values or {})
    out, current, found, refs = [], None, False, 0

    def flush():  # keys not in the section yet go after its last non-blank line
        add = [f"{k} = {v}\n" for k, v in pending.items() if v is not None]
        pending.clear()
        at = len(out)
        while at > 0 and not out[at - 1].strip():
            at -= 1
        out[at:at] = add

    for line in lines:
        s = line.strip()
        if is_header(s):
            if current == profile:
                flush()
            current = section_name(s)
            if current == profile:
                found = True
                if rename:
                    line = header(rename) + "\n"
            out.append(line)
            continue
        if is_setting(s):
            k, v = (x.strip() for x in s.split("=", 1))
            if current == profile and k in pending:
                new = pending.pop(k)
                if new is None:
                    continue
                line = f"{k} = {new}\n"
            elif rename and k == "source_profile" and v == profile:
                line = f"{k} = {rename}\n"
                refs += 1
        out.append(line)
    if current == profile:
        flush()
    if not found and any(v is not None for v in pending.values()):
        if out and not out[-1].endswith("\n"):
            out[-1] += "\n"
        if out and out[-1].strip():
            out.append("\n")
        out.append(header(rename or profile) + "\n")
        out += [f"{k} = {v}\n" for k, v in pending.items() if v is not None]
    if out != lines:
        fileio.write_atomic(paths.CONFIG, out, mode)
    return refs


def remove(profile):
    """Delete the profile's section header and setting lines; comments and blank lines stay (requirement 11.8)."""
    lines, mode = fileio.read_lines(paths.CONFIG)
    out, inside = [], False
    for line in lines:
        s = line.strip()
        if is_header(s):
            inside = section_name(s) == profile
            if inside:
                continue
        elif inside and s and not s.startswith(("#", ";")):
            continue
        out.append(line)
    while out and not out[-1].strip():  # the blank line that separated a removed last section
        out.pop()
    if out != lines:
        fileio.write_atomic(paths.CONFIG, out, mode)
