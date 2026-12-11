#!/usr/bin/env python3
"""Rotate the long-term AWS access keys of every key profile in ~/.aws/credentials on this Mac.

Each key profile has its own settings (auto rotation on/off, period 1/7/15/30 days) in
~/Library/Application Support/AccessKeyRotate/settings.json. launchd runs this script once a day; it rotates the
profiles whose auto rotation is on and whose key is due.

Rotation of one profile (rotate()):
  1. Guard (status()): the key works, belongs to an IAM user with exactly this one key, the file has the secret line,
     and no other profile uses the same key.
  2. Create a new key; write it into that profile only (secret never printed, logged or put in argv).
  3. Check the new key with sts:GetCallerIdentity (same ARN; retries while IAM propagates).
  4. Deactivate the old key, check again, then delete the old key.
  If step 3 fails, the old key is written back and the new key is deleted.
  If writing the old key back fails too, both keys are kept (the file content is unknown) and the profile stops.
  5. Tag the IAM user (ManageBy, AccessKey-CreateDate, AccessKey-ExpireDate, key description); a tag error is only a warning.

Usage:
  python3 rotate_host_key.py --list [--json]                    # all key profiles (no change)
  python3 rotate_host_key.py --profile P --check | --json       # one profile (no change)
  python3 rotate_host_key.py --profile P --force                # rotate one profile now
  python3 rotate_host_key.py --profile P --configure [--auto on|off] [--period 1|7|15|30]
  python3 rotate_host_key.py --profile P --tag                  # tag the current key without rotating
  python3 rotate_host_key.py --profile P --add [--region R] [--output O] [--period N] [--auto on|off] [--rotate-now]
                                                                # register a new key profile; key JSON on stdin only
  python3 rotate_host_key.py --profile P --edit [--rename N] [--region R|none] [--output O|none]
  python3 rotate_host_key.py [--auto]                           # launchd: rotate due profiles with auto on
Standard library + AWS CLI only, so launchd can run it with /usr/bin/python3.
"""
import argparse
import fcntl
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

CREDENTIALS = os.path.expanduser("~/.aws/credentials")
CONFIG = os.path.expanduser("~/.aws/config")
LOG = os.path.expanduser("~/Library/Logs/accesskey-rotate.log")
APP_DIR = os.path.expanduser("~/Library/Application Support/AccessKeyRotate")
SETTINGS = os.path.join(APP_DIR, "settings.json")
LOCK = os.path.join(APP_DIR, "rotate.lock")
PERIODS = (1, 7, 15, 30)
DEFAULT_PERIOD = 30
DUE_MARGIN = timedelta(hours=1)  # daily 10:30 check must not push a 1-day period to 2 days
NAME_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")         # profile names this tool creates (requirement 9.2)
KEY_ID_RE = re.compile(r"^AKIA[A-Z0-9]{16}$")            # long-term keys only (9.3)
REGION_RE = re.compile(r"^[a-z]{2}(-[a-z]+)+-\d$")      # ap-northeast-2, us-gov-west-1 (10.2)
OUTPUTS = ("json", "text", "table", "yaml", "yaml-stream")
DEFAULT_CHECK_TIME = "10:30"                                # daily launchd check (requirement 12)
CHECK_TIME_RE = re.compile(r"^([01]\d|2[0-3]):(00|15|30|45)$")  # 15-minute steps
AWS = next((p for p in ("/usr/local/bin/aws", "/opt/homebrew/bin/aws", "/usr/local/aws-cli/aws") if os.path.exists(p)), "aws")

# Stop messages per guard problem (requirements 2.1-2.6); {..} filled from status() info.
PROBLEM_TEXT = {
    "sts": "중단: 키로 접속할 수 없습니다({detail}).",
    "not_user": "중단: IAM 사용자 키가 아닙니다({arn}). IAM 사용자의 키만 교체합니다.",
    "iam": "중단: 키 목록을 읽지 못했습니다({detail}).",
    "keys": "중단: 키가 {key_count}개이거나 credentials 파일의 키와 다릅니다({key_list}). 직접 확인하세요.",
    "credentials": "중단: credentials 파일의 [{profile}]에 aws_secret_access_key 줄이 없습니다. 파일을 확인하세요.",
    "shared": "중단: 같은 키를 다른 프로파일({shared_with})도 씁니다. 한 프로파일만 남긴 뒤 교체하세요.",
}


def mask(key_id):
    return f"{key_id[:4]}****{key_id[-4:]}"


def log(msg, profile=None):
    stamp = datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S")
    line = f"{stamp} [{profile}] {msg}" if profile else f"{stamp} {msg}"
    print(line, flush=True)  # flushed so the app can show progress line by line
    os.makedirs(os.path.dirname(LOG), exist_ok=True)
    with open(LOG, "a", encoding="utf-8") as f:
        f.write(line + "\n")


def notify(title, text):
    """macOS notification (best effort)."""
    subprocess.run(["osascript", "-e", f'display notification "{text}" with title "{title}"'], capture_output=True)


def aws(profile, *args, creds_file=None):
    """Run the AWS CLI with a profile; returns parsed JSON (None for empty output).
    creds_file: another credentials file (key check before registering, requirement 9.4)."""
    env = {**os.environ, "AWS_PAGER": ""}
    if creds_file:
        env["AWS_SHARED_CREDENTIALS_FILE"] = creds_file
    r = subprocess.run([AWS, *args, "--profile", profile, "--output", "json"], capture_output=True, text=True, env=env)
    if r.returncode:
        raise RuntimeError(f"aws {' '.join(args[:2])}: {r.stderr.strip()[:300]}")
    return json.loads(r.stdout) if r.stdout.strip() else None


# ---------- ~/.aws/credentials: read key profiles, change two lines of one profile, keep everything else ----------

def read_sections():
    """{profile: {key: value}} for every [section] in file order."""
    sections, current = {}, None
    if not os.path.exists(CREDENTIALS):
        return sections
    with open(CREDENTIALS, encoding="utf-8") as f:
        for line in f:
            s = line.strip()
            if s.startswith("[") and s.endswith("]"):
                current = sections.setdefault(s[1:-1].strip(), {})
            elif current is not None and "=" in s and not s.startswith(("#", ";")):
                k, v = s.split("=", 1)
                current[k.strip()] = v.strip()
    return sections


def read_section(profile):
    return read_sections().get(profile, {})


def key_profiles():
    """Names of the sections that hold an access key, in file order."""
    return [name for name, keys in read_sections().items() if keys.get("aws_access_key_id")]


def write_section(profile, key_id, secret):
    out, inside, done = [], False, set()
    with open(CREDENTIALS, encoding="utf-8") as f:
        lines = f.readlines()
    for line in lines:
        s = line.strip()
        if s.startswith("[") and s.endswith("]"):
            inside = s[1:-1].strip() == profile
        elif inside and "=" in s and not s.startswith(("#", ";")):
            k = s.split("=", 1)[0].strip()
            if k == "aws_access_key_id":
                line, _ = f"aws_access_key_id = {key_id}\n", done.add(k)
            elif k == "aws_secret_access_key":
                line, _ = f"aws_secret_access_key = {secret}\n", done.add(k)
        out.append(line)
    if done != {"aws_access_key_id", "aws_secret_access_key"}:
        raise RuntimeError(f"{CREDENTIALS}의 [{profile}]에 키 두 줄이 없습니다. 파일을 바꾸지 않았습니다.")
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(CREDENTIALS), prefix=".credentials.")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.writelines(out)
    os.chmod(tmp, 0o600)
    os.replace(tmp, CREDENTIALS)  # atomic: never a half-written file


def write_atomic(path, lines, mode):
    """Write lines to path through a temp file in the same folder (never a half-written file)."""
    folder = os.path.dirname(path)
    os.makedirs(folder, mode=0o700, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=folder, prefix="." + os.path.basename(path) + ".")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.writelines(lines)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def read_lines(path):
    if not os.path.exists(path):
        return [], 0o600
    with open(path, encoding="utf-8") as f:
        return f.readlines(), os.stat(path).st_mode & 0o777


def append_credentials(profile, key_id, secret):
    """Add a [profile] section with the two key lines at the end of the credentials file (requirement 9.7)."""
    lines, _ = read_lines(CREDENTIALS)
    if lines and not lines[-1].endswith("\n"):
        lines[-1] += "\n"
    if lines and lines[-1].strip():
        lines.append("\n")
    lines += [f"[{profile}]\n", f"aws_access_key_id = {key_id}\n", f"aws_secret_access_key = {secret}\n"]
    write_atomic(CREDENTIALS, lines, 0o600)


def rename_credentials(old, new):
    """Rename only the [old] section header of the credentials file (requirement 10.5)."""
    lines, _ = read_lines(CREDENTIALS)
    out = [f"[{new}]\n" if l.strip() == f"[{old}]" else l for l in lines]
    if out != lines:
        write_atomic(CREDENTIALS, out, 0o600)  # the credentials file is always 600 (SEC-05)


def remove_credentials(profile):
    """Delete the whole [profile] section of the credentials file (requirement 11.8). No backup of the secret."""
    lines, _ = read_lines(CREDENTIALS)
    out, inside = [], False
    for line in lines:
        s = line.strip()
        if s.startswith("[") and s.endswith("]"):
            inside = s[1:-1].strip() == profile
        if not inside:
            out.append(line)
    while out and not out[-1].strip():  # no trailing blank lines left behind
        out.pop()
    write_atomic(CREDENTIALS, out, 0o600)


# ---------- ~/.aws/config: [default] and [profile X] sections ----------

def config_name(header):
    """"[profile x]" -> "x", "[default]" -> "default", other sections (sso-session ...) -> None."""
    h = header.strip()[1:-1].strip()
    if h == "default":
        return "default"
    return h[len("profile "):].strip() if h.startswith("profile ") else None


def config_header(profile):
    return "[default]" if profile == "default" else f"[profile {profile}]"


def read_config():
    """{profile: {key: value}} of the config file."""
    out, current = {}, None
    for line in read_lines(CONFIG)[0]:
        s = line.strip()
        if s.startswith("[") and s.endswith("]"):
            name = config_name(s)
            current = out.setdefault(name, {}) if name is not None else None
        elif current is not None and "=" in s and not s.startswith(("#", ";")):
            k, v = s.split("=", 1)
            current[k.strip()] = v.strip()
    return out


def edit_config(profile, values=None, rename=None):
    """Change the config file line by line (requirement 10.3, 10.5): set or delete (None) keys of one section,
    rename its header and every "source_profile = profile" line. Comments, other lines and the file mode stay.
    Returns how many source_profile lines changed."""
    lines, mode = read_lines(CONFIG)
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
        if s.startswith("[") and s.endswith("]"):
            if current == profile:
                flush()
            current = config_name(s)
            if current == profile:
                found = True
                if rename:
                    line = config_header(rename) + "\n"
            out.append(line)
            continue
        if "=" in s and not s.startswith(("#", ";")):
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
        out.append(config_header(rename or profile) + "\n")
        out += [f"{k} = {v}\n" for k, v in pending.items() if v is not None]
    if out != lines:
        write_atomic(CONFIG, out, mode)
    return refs


def remove_config(profile):
    """Delete the profile's config section header and its setting lines; comments, blank lines,
    other sections and the file mode stay (requirement 11.8)."""
    lines, mode = read_lines(CONFIG)
    out, inside = [], False
    for line in lines:
        s = line.strip()
        if s.startswith("[") and s.endswith("]"):
            inside = config_name(s) == profile
            if inside:
                continue
        elif inside and s and not s.startswith(("#", ";")):
            continue
        out.append(line)
    while out and not out[-1].strip():  # the blank line that separated a removed last section
        out.pop()
    if out != lines:
        write_atomic(CONFIG, out, mode)


# ---------- settings: {"version": 1, "profiles": {name: {"auto": bool, "period_days": int}}} ----------

def load_settings():
    try:
        with open(SETTINGS, encoding="utf-8") as f:
            data = json.load(f)
    except FileNotFoundError:
        data = {}
    data.setdefault("version", 1)
    data.setdefault("profiles", {})
    return data


def profile_settings(settings, profile):
    entry = settings["profiles"].get(profile, {})
    period = entry.get("period_days")
    return {"auto": bool(entry.get("auto", False)), "period_days": period if period in PERIODS else DEFAULT_PERIOD}


def check_time(settings):
    value = settings.get("check_time")
    return value if isinstance(value, str) and CHECK_TIME_RE.match(value) else DEFAULT_CHECK_TIME


def save_settings(settings):
    os.makedirs(APP_DIR, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=APP_DIR, prefix=".settings.")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(settings, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp, SETTINGS)


# ---------- state of one profile ----------

def caller_arn(profile, tries=12):
    """sts:GetCallerIdentity with the profile as written now; a new key takes a few seconds to work."""
    for i in range(tries):
        try:
            return aws(profile, "sts", "get-caller-identity")["Arn"]
        except RuntimeError:
            if i == tries - 1:
                raise
            time.sleep(5)


def status(profile, sections=None, settings=None, now=None, config=None):
    """Read-only state and guards of one key profile. Returns (info, the single key or None if a guard fails)."""
    sections = read_sections() if sections is None else sections
    settings = load_settings() if settings is None else settings
    config = read_config() if config is None else config
    now = now or datetime.now(timezone.utc)
    section = sections.get(profile, {})
    key_id = section.get("aws_access_key_id", "")
    info = {"profile": profile, "key_id": mask(key_id) if key_id else None, **profile_settings(settings, profile),
            "region": config.get(profile, {}).get("region"), "output": config.get(profile, {}).get("output"),
            "referenced_by": [n for n, c in config.items() if c.get("source_profile") == profile]}

    def stop(problem, **extra):
        info.update(problem=problem, **extra)
        info["message"] = PROBLEM_TEXT[problem].format(**{**info, "detail": info.get("detail", "")})
        return info, None

    try:
        ident = aws(profile, "sts", "get-caller-identity")
    except RuntimeError as e:
        return stop("sts", detail=str(e))
    info.update(account=ident["Account"], arn=ident["Arn"])
    if ":user/" not in ident["Arn"]:
        return stop("not_user")
    info["user"] = user = ident["Arn"].rsplit("/", 1)[-1]
    try:
        keys = aws(profile, "iam", "list-access-keys", "--user-name", user)["AccessKeyMetadata"]
    except RuntimeError as e:
        return stop("iam", detail=str(e))
    info["keys"] = [{"id": mask(k["AccessKeyId"]), "status": k["Status"], "created": k["CreateDate"]} for k in keys]
    if len(keys) != 1 or keys[0]["AccessKeyId"] != key_id:
        return stop("keys", key_count=len(keys), key_list=", ".join(k["id"] + " " + k["status"] for k in info["keys"]))
    if not section.get("aws_secret_access_key"):
        return stop("credentials")  # rollback would be impossible without the old secret
    shared = [n for n, s in sections.items() if n != profile and s.get("aws_access_key_id") == key_id]
    if shared:
        return stop("shared", shared_with=", ".join(shared))
    key = keys[0]
    created = datetime.fromisoformat(key["CreateDate"].replace("Z", "+00:00"))
    due_at = created + timedelta(days=info["period_days"])
    info.update(key_status=key["Status"], created=created.isoformat(), age_days=(now - created).days,
                due_at=due_at.isoformat(), due=now >= due_at - DUE_MARGIN)
    return info, key


def list_status():
    sections, settings, config = read_sections(), load_settings(), read_config()
    names = [n for n, s in sections.items() if s.get("aws_access_key_id")]
    with ThreadPoolExecutor(max_workers=8) as pool:  # AWS calls of different profiles at the same time
        infos = list(pool.map(lambda n: status(n, sections, settings, config=config)[0], names))
    return {"profiles": infos, "periods": list(PERIODS), "check_time": check_time(settings), "settings_path": SETTINGS}


def current_line(info):
    due = datetime.fromisoformat(info["due_at"]).astimezone().strftime("%Y-%m-%d")
    return (f"현재 키 {info['key_id']} {info['key_status']}, {info['age_days']}일 지남"
            f"(주기 {info['period_days']}일, 교체 예정 {due})")


# ---------- user tags (requirement 8) ----------

TOOL_TAG = ("ManageBy", "AccessKey-Rotate")


def tag_set(key_id, created, period, mode=None):
    """User tags for a key: fixed tags plus the key description tag (key = access key ID, as the IAM console does).
    created: aware datetime of the key; mode: "자동", "수동" or None (--tag). IAM tag values allow no comma."""
    created = created.astimezone()
    expire = created + timedelta(days=period)
    how = f"{mode}으로 " if mode else ""
    desc = (f"Rotate 프로그램에 의해 {created.year}년 {created.month}월 {created.day}일 {created:%H:%M}에 {how}교체되었으며 "
            f"만료일은 {expire.year}년 {expire.month}월 {expire.day}일 입니다.")
    return {TOOL_TAG[0]: TOOL_TAG[1], "AccessKey-CreateDate": f"{created:%Y-%m-%d}",
            "AccessKey-ExpireDate": f"{expire:%Y-%m-%d}", key_id: desc}


def apply_tags(profile, user, key_id, created, period, mode=None, old_key_id=None):
    """Tag the user; remove the old key's description tag. Errors are warnings: the key change itself is done."""
    tags = tag_set(key_id, created, period, mode)
    try:
        aws(profile, "iam", "tag-user", "--user-name", user,
            "--tags", json.dumps([{"Key": k, "Value": v} for k, v in tags.items()], ensure_ascii=False))
        if old_key_id:
            aws(profile, "iam", "untag-user", "--user-name", user, "--tag-keys", old_key_id)
    except RuntimeError as e:
        log(f"경고: 태그를 붙이지 못했습니다({e}). 키 교체는 끝났습니다.", profile)
        return False
    log(f"태그 붙임: ManageBy, AccessKey-CreateDate {tags['AccessKey-CreateDate']}, "
        f"AccessKey-ExpireDate {tags['AccessKey-ExpireDate']}, 키 설명", profile)
    return True


# ---------- rotation ----------

def rotate(profile, info, old, mode="수동"):
    """Rotate one profile whose guards passed. Returns 0 (done) or 1 (failed, rolled back or both keys kept)."""
    user, arn = info["user"], info["arn"]
    saved = read_section(profile)  # old values, kept in memory only for rollback
    new = aws(profile, "iam", "create-access-key", "--user-name", user)["AccessKey"]
    log(f"새 키 {mask(new['AccessKeyId'])} 만듦", profile)
    try:
        write_section(profile, new["AccessKeyId"], new["SecretAccessKey"])
        if caller_arn(profile) != arn:
            raise RuntimeError("새 키의 사용자가 다릅니다")
        log("새 키로 접속 확인", profile)
    except Exception as e:  # noqa: BLE001 - roll back to the old key and remove the new one
        try:
            write_section(profile, saved["aws_access_key_id"], saved["aws_secret_access_key"])
        except Exception as e2:  # noqa: BLE001 - file content unknown: keep both keys, delete nothing
            log(f"실패, 옛 키로 되돌리지 못함: {e2} (원인: {e}). 옛 키 {mask(old['AccessKeyId'])}와 "
                f"새 키 {mask(new['AccessKeyId'])}를 모두 남겼습니다. credentials 파일을 확인하세요.", profile)
            notify("AWS 액세스 키 교체 실패", f"{profile}: 옛 키로 되돌리지 못했습니다. 로그를 확인하세요.")
            return 1
        try:
            aws(profile, "iam", "delete-access-key", "--user-name", user, "--access-key-id", new["AccessKeyId"])
        except RuntimeError as e2:
            log(f"새 키 삭제 실패: {e2}", profile)
        log(f"실패, 옛 키로 되돌림: {e}", profile)
        notify("AWS 액세스 키 교체 실패", f"{profile}: 옛 키로 되돌렸습니다. 로그를 확인하세요.")
        return 1
    finally:
        new["SecretAccessKey"] = saved["aws_secret_access_key"] = None

    aws(profile, "iam", "update-access-key", "--user-name", user, "--access-key-id", old["AccessKeyId"],
        "--status", "Inactive")
    caller_arn(profile)
    aws(profile, "iam", "delete-access-key", "--user-name", user, "--access-key-id", old["AccessKeyId"])
    created = new.get("CreateDate")
    created = datetime.fromisoformat(created.replace("Z", "+00:00")) if created else datetime.now(timezone.utc)
    apply_tags(profile, user, new["AccessKeyId"], created, info["period_days"], mode, old_key_id=old["AccessKeyId"])
    log(f"옛 키 {mask(old['AccessKeyId'])} 비활성화 후 삭제. 교체 완료", profile)
    notify("AWS 액세스 키 교체 완료", f"{profile}: 새 키 {mask(new['AccessKeyId'])}")
    return 0


def run_profile(profile, force):
    """Guard, decide and rotate one profile. Returns 0 (done or not due), 1 (failed) or 2 (stopped by a guard)."""
    try:
        info, old = status(profile)
        if info.get("problem"):
            log(info["message"], profile)
            notify("AWS 액세스 키 교체 중단", f"{profile}: 키 상태를 확인하세요. 로그를 보세요.")
            return 2
        log(current_line(info), profile)
        if not force and not info["due"]:
            due = datetime.fromisoformat(info["due_at"]).astimezone().strftime("%Y-%m-%d %H:%M")
            log(f"교체하지 않음 (교체 예정 {due})", profile)
            return 0
        return rotate(profile, info, old, mode="수동" if force else "자동")
    except Exception as e:  # noqa: BLE001 - one profile's error must not stop the others
        log(f"오류: {e}", profile)
        notify("AWS 액세스 키 교체 오류", f"{profile}: 로그를 확인하세요.")
        return 1


# ---------- register and edit profiles (requirements 9, 10) ----------

def name_problem(name):
    """Why a new profile name cannot be used, or None."""
    if not NAME_RE.match(name or ""):
        return "영문·숫자·. _ - 1~64자만 쓸 수 있습니다"
    if name in read_sections() or name in read_config():
        return "이미 있는 프로파일입니다"
    return None


def verify_new_key(key_id, secret):
    """Check a key before it is registered, through a temp credentials file that is removed at once (9.4, 9.5).
    Returns (identity, problem message or None)."""
    os.makedirs(APP_DIR, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=APP_DIR, prefix=".verify.")  # 600
    info = {"profile": "새 프로파일", "detail": ""}
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(f"[verify]\naws_access_key_id = {key_id}\naws_secret_access_key = {secret}\n")
        try:
            ident = aws("verify", "sts", "get-caller-identity", creds_file=tmp)
        except RuntimeError as e:
            return None, PROBLEM_TEXT["sts"].format(**{**info, "detail": e})
        info.update(account=ident["Account"], arn=ident["Arn"])
        if ":user/" not in ident["Arn"]:
            return None, PROBLEM_TEXT["not_user"].format(**info)
        info["user"] = ident["Arn"].rsplit("/", 1)[-1]
        try:
            keys = aws("verify", "iam", "list-access-keys", "--user-name", info["user"], creds_file=tmp)["AccessKeyMetadata"]
        except RuntimeError as e:
            return None, PROBLEM_TEXT["iam"].format(**{**info, "detail": e})
        if len(keys) != 1 or keys[0]["AccessKeyId"] != key_id:
            return None, PROBLEM_TEXT["keys"].format(key_count=len(keys), key_list=", ".join(
                mask(k["AccessKeyId"]) + " " + k["Status"] for k in keys))
        return info, None
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def add_profile(a):
    """Register a new key profile from the key JSON on stdin (requirement 9). Returns an exit code."""
    problem = name_problem(a.profile)
    if problem:
        log(f"중단: 프로파일 이름 {a.profile}을 쓸 수 없습니다({problem}).")
        return 2
    try:
        data = json.loads(sys.stdin.read() or "{}")
    except json.JSONDecodeError:
        data = {}
    key_id = str(data.get("aws_access_key_id", "")).strip()
    secret = str(data.get("aws_secret_access_key", "")).strip()
    data = None
    if not KEY_ID_RE.match(key_id) or len(secret) != 40:
        log("중단: 장기 액세스 키 형식이 아닙니다.", a.profile)
        return 2
    owner = next((n for n, sec in read_sections().items() if sec.get("aws_access_key_id") == key_id), None)
    if owner:
        log(f"중단: 이 키는 이미 프로파일 {owner}에 등록돼 있습니다.", a.profile)
        return 2
    try:
        ident, problem = verify_new_key(key_id, secret)
        if problem:
            log(problem, a.profile)
            return 2
        with Lock() as locked:
            if not locked:
                log("중단: 다른 교체가 진행 중입니다.")
                return 2
            append_credentials(a.profile, key_id, secret)
            secret = None
            edit_config(a.profile, {k: v for k, v in (("region", a.region), ("output", a.output)) if v})
            settings = load_settings()
            entry = profile_settings(settings, a.profile)
            entry["auto"] = a.auto == "on"
            if a.period:
                entry["period_days"] = a.period
            settings["profiles"][a.profile] = entry
            save_settings(settings)
            log(f"등록: 계정 {ident['account']}, IAM 사용자 {ident['user']}, 키 {mask(key_id)}, "
                f"리전 {a.region or '기본'}, 출력 {a.output or '기본'}", a.profile)
            print(json.dumps({"profile": a.profile, "account": ident["account"], "user": ident["user"],
                              "key_id": mask(key_id)}, ensure_ascii=False), flush=True)
            return run_profile(a.profile, force=True) if a.rotate_now else 0
    finally:
        secret = None


def edit_profile(a):
    """Rename a profile and change its default region / output format (requirement 10). Returns an exit code."""
    def bad(msg):
        log(f"중단: {msg}", a.profile)
        return 2
    if a.rename is not None and a.rename != a.profile:
        problem = name_problem(a.rename)
        if problem:
            return bad(f"프로파일 이름 {a.rename}을 쓸 수 없습니다({problem}).")
    if a.region is not None and a.region != "none" and not REGION_RE.match(a.region):
        return bad(f"리전 형식이 아닙니다({a.region}).")
    if a.output is not None and a.output not in OUTPUTS + ("none",):
        return bad(f"출력 형식이 아닙니다({a.output}).")
    rename = a.rename if a.rename not in (None, a.profile) else None
    values = {k: (None if v == "none" else v) for k, v in (("region", a.region), ("output", a.output)) if v is not None}
    if not rename and not values:
        return bad("바꿀 항목이 없습니다.")
    with Lock() as locked:
        if not locked:
            log("중단: 다른 교체가 진행 중입니다.")
            return 2
        before = read_config().get(a.profile, {})
        refs = edit_config(a.profile, values, rename)
        name = a.profile
        if rename:
            rename_credentials(a.profile, rename)
            settings = load_settings()
            if a.profile in settings["profiles"]:
                settings["profiles"][rename] = settings["profiles"].pop(a.profile)
                save_settings(settings)
            name = rename
            log(f"이름 변경: {a.profile} → {rename}, source_profile {refs}곳 함께 바꿈. "
                "이 이름을 쓰는 외부 도구(Terraform, 스크립트 등)는 직접 고치세요.", rename)
        labels = {"region": "리전", "output": "출력"}
        for k, v in values.items():
            log(f"{labels[k]}: {before.get(k) or '기본'} → {v or '기본'}", name)
        after = read_config().get(name, {})
        print(json.dumps({"profile": name, "renamed_from": a.profile if rename else None, "region": after.get("region"),
                          "output": after.get("output"), "references_updated": refs}, ensure_ascii=False))
        return 0


def delete_profile(a):
    """Delete a key profile from this Mac, and its IAM key when asked (requirement 11). Returns an exit code."""
    refs = [n for n, c in read_config().items() if c.get("source_profile") == a.profile]
    if refs:
        more = "..." if len(refs) > 3 else ""
        log(f"중단: 다른 프로파일 {len(refs)}개가 {a.profile}를 source_profile로 씁니다({', '.join(refs[:3])}{more}). "
            "그 프로파일을 먼저 지우거나 고치세요.", a.profile)
        return 2
    with Lock() as locked:
        if not locked:
            log("중단: 다른 교체가 진행 중입니다.")
            return 2
        key_id = read_section(a.profile).get("aws_access_key_id", "")
        deleted = False
        if a.delete_key:
            def stop(why):
                log(f"중단: {why}. AWS 키를 지우지 않았고 이 Mac에서도 지우지 않았습니다. "
                    "이 Mac에서만 지우려면 IAM 키 삭제를 끄세요.", a.profile)
                return 2
            try:
                arn = aws(a.profile, "sts", "get-caller-identity")["Arn"]
            except RuntimeError as e:
                return stop(f"키로 접속할 수 없습니다({e})")
            if ":user/" not in arn:
                return stop(f"IAM 사용자 키가 아닙니다({arn})")
            user = arn.rsplit("/", 1)[-1]
            try:
                keys = [k["AccessKeyId"] for k in
                        aws(a.profile, "iam", "list-access-keys", "--user-name", user)["AccessKeyMetadata"]]
            except RuntimeError as e:
                return stop(f"키 목록을 읽지 못했습니다({e})")
            if key_id not in keys:
                return stop(f"이 키({mask(key_id)})가 IAM 사용자 {user}의 키 목록에 없습니다")
            # the key's description tag; the tool's user tags too when this was the user's only key
            drop = [key_id] + (["ManageBy", "AccessKey-CreateDate", "AccessKey-ExpireDate"] if len(keys) == 1 else [])
            try:  # tags first: once the key is gone its credentials cannot call IAM
                aws(a.profile, "iam", "untag-user", "--user-name", user, "--tag-keys", *drop)
                tags_note = "태그 지움"
            except RuntimeError as e:
                log(f"경고: 태그를 지우지 못했습니다({e}). 키 삭제는 계속합니다.", a.profile)
                tags_note = "태그는 남음"
            try:  # no deactivation first: an inactive key cannot delete itself
                aws(a.profile, "iam", "delete-access-key", "--user-name", user, "--access-key-id", key_id)
            except RuntimeError as e:
                log(f"오류: IAM 키를 지우지 못했습니다({e}). 이 Mac에서도 지우지 않았습니다.", a.profile)
                return 1
            log(f"IAM 키 {mask(key_id)} 삭제, {tags_note}", a.profile)
            deleted = True
        remove_credentials(a.profile)
        remove_config(a.profile)
        settings = load_settings()
        if settings["profiles"].pop(a.profile, None) is not None:
            save_settings(settings)
        log(f"삭제: 이 Mac에서 프로파일을 지웠습니다(키 {mask(key_id)}, AWS 키 {'지움' if deleted else '남김'}).", a.profile)
        print(json.dumps({"profile": a.profile, "key_id": mask(key_id), "iam_key_deleted": deleted}, ensure_ascii=False))
        return 0


class Lock:
    """Only one rotation at a time (app and launchd share the credentials file)."""

    def __enter__(self):
        os.makedirs(APP_DIR, exist_ok=True)
        self.f = open(LOCK, "w")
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


def worst(codes):
    return 1 if 1 in codes else 2 if 2 in codes else 0


def main():
    p = argparse.ArgumentParser(description="AWS 액세스 키 교체(credentials 파일의 키 프로파일)")
    p.add_argument("--list", action="store_true", help="모든 키 프로파일 상태(바꾸지 않음)")
    p.add_argument("--profile", help="프로파일 하나만")
    p.add_argument("--check", action="store_true", help="교체하지 않고 상태만 기록")
    p.add_argument("--json", action="store_true", help="상태를 JSON으로 출력(앱용, 로그·알림 없음)")
    p.add_argument("--force", action="store_true", help="나이와 관계없이 지금 교체(--profile 필요)")
    p.add_argument("--configure", action="store_true", help="설정 바꾸기(--profile 필요)")
    p.add_argument("--tag", action="store_true", help="교체하지 않고 현재 키에 사용자 태그 붙이기(--profile 필요)")
    p.add_argument("--add", action="store_true", help="새 프로파일 등록(키 JSON은 표준 입력으로만)")
    p.add_argument("--edit", action="store_true", help="프로파일 이름·기본 리전·출력 형식 바꾸기")
    p.add_argument("--delete", action="store_true", help="프로파일 삭제(이 Mac의 credentials·config·설정에서)")
    p.add_argument("--delete-key", action="store_true", help="--delete와 함께: AWS의 그 IAM 액세스 키도 삭제")
    p.add_argument("--rename", help="--edit와 함께: 새 프로파일 이름")
    p.add_argument("--region", help="--add, --edit와 함께: 기본 리전(--edit에서 none은 지움)")
    p.add_argument("--output", help="--add, --edit와 함께: 출력 형식 json|text|table|yaml|yaml-stream(--edit에서 none은 지움)")
    p.add_argument("--rotate-now", action="store_true", help="--add와 함께: 등록 뒤 바로 한 번 교체")
    p.add_argument("--auto", nargs="?", const="run", choices=["run", "on", "off"],
                   help="인자 없이: 자동 교체 실행. --configure와 함께: on|off")
    p.add_argument("--period", type=int, choices=PERIODS, help="교체 주기(일), --configure와 함께")
    p.add_argument("--check-time", metavar="HH:MM", help="매일 확인 시간(15분 단위). launchd 등록은 앱이 맞춤")
    p.add_argument("--max-age-days", type=int, help=argparse.SUPPRESS)  # old launchd argument, ignored
    a = p.parse_args()

    if a.list:
        data = list_status()
        if a.json:
            print(json.dumps(data, ensure_ascii=False))
            return 0
        for i in data["profiles"]:
            auto = "자동 켜짐" if i["auto"] else "자동 꺼짐"
            if i.get("problem"):
                print(f"{i['profile']}: {auto}, 주기 {i['period_days']}일, {i['message']}")
            else:
                print(f"{i['profile']}: {auto}, {current_line(i)}")
        return 0

    if a.check_time is not None:  # one value for all profiles (requirement 12)
        if not CHECK_TIME_RE.match(a.check_time):
            p.error(f"확인 시간은 HH:MM, 분은 00·15·30·45입니다: {a.check_time}")
        settings = load_settings()
        settings["check_time"] = a.check_time
        save_settings(settings)
        log(f"설정: 확인 시간 {a.check_time}")
        print(json.dumps({"check_time": a.check_time}, ensure_ascii=False))
        return 0

    if a.profile is None and (a.check or a.json or a.force or a.configure or a.tag or a.add or a.edit
                              or a.delete):
        p.error("--check, --json, --force, --configure, --tag, --add, --edit, --delete 에는 --profile 이 필요합니다")
    if a.delete_key and not a.delete:
        p.error("--delete-key 는 --delete 와 함께 씁니다")
    if a.add:  # the profile does not exist yet (requirement 9)
        if a.region and not REGION_RE.match(a.region):
            p.error(f"리전 형식이 아닙니다: {a.region}")
        if a.output and a.output not in OUTPUTS:
            p.error(f"출력 형식이 아닙니다: {a.output}")
        if a.auto == "run":
            p.error("--add 에는 --auto on 또는 --auto off 를 씁니다")
        return add_profile(a)
    if a.profile is not None and a.profile not in key_profiles():
        log(f"중단: 키 프로파일 {a.profile}이 credentials 파일에 없습니다.")
        return 2

    if a.edit:
        return edit_profile(a)

    if a.delete:
        return delete_profile(a)

    if a.configure:
        if a.auto == "run":
            p.error("--configure 에는 --auto on 또는 --auto off 를 씁니다")
        settings = load_settings()
        entry = profile_settings(settings, a.profile)
        if a.auto in ("on", "off"):
            entry["auto"] = a.auto == "on"
        if a.period:
            entry["period_days"] = a.period
        settings["profiles"][a.profile] = entry
        save_settings(settings)
        log(f"설정: 자동 교체 {'켜짐' if entry['auto'] else '꺼짐'}, 주기 {entry['period_days']}일", a.profile)
        print(json.dumps({"profile": a.profile, **entry}, ensure_ascii=False))
        return 0

    if a.json:  # masked key IDs and dates only; never the secret
        print(json.dumps(status(a.profile)[0], ensure_ascii=False))
        return 0

    if a.tag:  # tags for the current key, no rotation (requirement 8.7)
        info, key = status(a.profile)
        if info.get("problem"):
            log(info["message"], a.profile)
            return 2
        created = datetime.fromisoformat(key["CreateDate"].replace("Z", "+00:00"))
        return 0 if apply_tags(a.profile, info["user"], key["AccessKeyId"], created, info["period_days"]) else 1

    if a.check:
        info, _ = status(a.profile)
        if info.get("problem"):
            log(info["message"], a.profile)
            return 2
        log(current_line(info), a.profile)
        log("교체하지 않음 (점검 모드)", a.profile)
        return 0

    with Lock() as locked:
        if not locked:
            log("중단: 다른 교체가 진행 중입니다.")
            return 2
        if a.profile is not None:  # --force, or a single profile by its settings
            return run_profile(a.profile, force=a.force)
        settings = load_settings()
        managed = [n for n in key_profiles() if profile_settings(settings, n)["auto"]]
        if not managed:
            log("자동 교체가 켜진 프로파일이 없습니다")
            return 0
        return worst([run_profile(n, force=False) for n in managed])


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:  # noqa: BLE001
        log(f"오류: {e}")
        notify("AWS 액세스 키 교체 오류", "로그를 확인하세요.")
        sys.exit(1)
