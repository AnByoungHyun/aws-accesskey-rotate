"""Read-only state and guards of key profiles (requirements 1, 2). Calls only sts and iam list-access-keys."""
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

from . import awscli, awsconfig, credentials, paths, rules, settings
from .rules import mask


def status(profile, sections=None, conf=None, now=None, config=None):
    """State and guards of one key profile. Returns (info, the single key or None if a guard fails)."""
    sections = credentials.read_sections() if sections is None else sections
    conf = settings.load() if conf is None else conf
    config = awsconfig.read_config() if config is None else config
    now = now or datetime.now(timezone.utc)
    section = sections.get(profile, {})
    key_id = section.get("aws_access_key_id", "")
    info = {"profile": profile, "key_id": mask(key_id) if key_id else None, **settings.profile(conf, profile),
            "region": config.get(profile, {}).get("region"), "output": config.get(profile, {}).get("output"),
            "referenced_by": [n for n, c in config.items() if c.get("source_profile") == profile]}

    def stop(problem, **extra):
        info.update(problem=problem, **extra)
        info["message"] = rules.PROBLEM_TEXT[problem].format(**{**info, "detail": info.get("detail", "")})
        return info, None

    try:
        ident = awscli.aws(profile, "sts", "get-caller-identity")
    except RuntimeError as e:
        return stop("sts", detail=str(e))
    info.update(account=ident["Account"], arn=ident["Arn"])
    if ":user/" not in ident["Arn"]:
        return stop("not_user")
    info["user"] = user = ident["Arn"].rsplit("/", 1)[-1]
    try:
        keys = awscli.aws(profile, "iam", "list-access-keys", "--user-name", user)["AccessKeyMetadata"]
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
                due_at=due_at.isoformat(), due=now >= due_at - rules.DUE_MARGIN)
    return info, key


def list_status():
    """All key profiles at once (8 threads), plus the values the app needs (list JSON)."""
    sections, conf, config = credentials.read_sections(), settings.load(), awsconfig.read_config()
    names = [n for n, s in sections.items() if s.get("aws_access_key_id")]
    with ThreadPoolExecutor(max_workers=8) as pool:  # AWS calls of different profiles at the same time
        infos = list(pool.map(lambda n: status(n, sections, conf, config=config)[0], names))
    return {"profiles": infos, "periods": list(rules.PERIODS), "check_time": settings.check_time(conf),
            "settings_path": paths.SETTINGS}


def current_line(info):
    due = datetime.fromisoformat(info["due_at"]).astimezone().strftime("%Y-%m-%d")
    return (f"현재 키 {info['key_id']} {info['key_status']}, {info['age_days']}일 지남"
            f"(주기 {info['period_days']}일, 교체 예정 {due})")
