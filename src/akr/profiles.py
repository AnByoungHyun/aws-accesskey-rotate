"""Register, edit and delete key profiles (requirements 9, 10, 11). Each change holds the rotation lock."""
import json
import os
import sys
import tempfile

from . import awscli, awsconfig, credentials, paths, report, rotation, rules, settings
from .lock import Lock
from .rules import mask

STOPPED = rotation.STOPPED


def _locked_out():
    report.log("중단: 다른 교체가 진행 중입니다.")
    return STOPPED


def name_problem(name):
    """Why a new profile name cannot be used, or None."""
    if not rules.NAME_RE.match(name or ""):
        return "영문·숫자·. _ - 1~64자만 쓸 수 있습니다"
    if name in credentials.read_sections() or name in awsconfig.read_config():
        return "이미 있는 프로파일입니다"
    return None


def verify_new_key(key_id, secret):
    """Check a key before it is registered, through a temp credentials file that is removed at once (9.4, 9.5).
    Returns (identity, problem message or None)."""
    os.makedirs(paths.APP_DIR, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=paths.APP_DIR, prefix=".verify.")  # 600
    info = {"profile": "새 프로파일", "detail": ""}
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(f"[verify]\naws_access_key_id = {key_id}\naws_secret_access_key = {secret}\n")
        try:
            ident = awscli.aws("verify", "sts", "get-caller-identity", creds_file=tmp)
        except RuntimeError as e:
            return None, rules.PROBLEM_TEXT["sts"].format(**{**info, "detail": e})
        info.update(account=ident["Account"], arn=ident["Arn"])
        if ":user/" not in ident["Arn"]:
            return None, rules.PROBLEM_TEXT["not_user"].format(**info)
        info["user"] = ident["Arn"].rsplit("/", 1)[-1]
        try:
            keys = awscli.aws("verify", "iam", "list-access-keys", "--user-name", info["user"],
                              creds_file=tmp)["AccessKeyMetadata"]
        except RuntimeError as e:
            return None, rules.PROBLEM_TEXT["iam"].format(**{**info, "detail": e})
        if len(keys) != 1 or keys[0]["AccessKeyId"] != key_id:
            return None, rules.PROBLEM_TEXT["keys"].format(key_count=len(keys), key_list=", ".join(
                mask(k["AccessKeyId"]) + " " + k["Status"] for k in keys))
        return info, None
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def add(a):
    """Register a new key profile from the key JSON on stdin (requirement 9). Returns an exit code."""
    problem = name_problem(a.profile)
    if problem:
        report.log(f"중단: 프로파일 이름 {a.profile}을 쓸 수 없습니다({problem}).")
        return STOPPED
    try:
        data = json.loads(sys.stdin.read() or "{}")
    except json.JSONDecodeError:
        data = {}
    key_id = str(data.get("aws_access_key_id", "")).strip()
    secret = str(data.get("aws_secret_access_key", "")).strip()
    data = None
    if not rules.KEY_ID_RE.match(key_id) or len(secret) != 40:
        report.log("중단: 장기 액세스 키 형식이 아닙니다.", a.profile)
        return STOPPED
    owner = next((n for n, sec in credentials.read_sections().items() if sec.get("aws_access_key_id") == key_id), None)
    if owner:
        report.log(f"중단: 이 키는 이미 프로파일 {owner}에 등록돼 있습니다.", a.profile)
        return STOPPED
    try:
        ident, problem = verify_new_key(key_id, secret)
        if problem:
            report.log(problem, a.profile)
            return STOPPED
        with Lock() as locked:
            if not locked:
                return _locked_out()
            credentials.append_section(a.profile, key_id, secret)
            secret = None
            awsconfig.edit(a.profile, {k: v for k, v in (("region", a.region), ("output", a.output)) if v})
            conf = settings.load()
            entry = settings.profile(conf, a.profile)
            entry["auto"] = a.auto == "on"
            if a.period:
                entry["period_days"] = a.period
            conf["profiles"][a.profile] = entry
            settings.save(conf)
            report.log(f"등록: 계정 {ident['account']}, IAM 사용자 {ident['user']}, 키 {mask(key_id)}, "
                       f"리전 {a.region or '기본'}, 출력 {a.output or '기본'}", a.profile)
            print(json.dumps({"profile": a.profile, "account": ident["account"], "user": ident["user"],
                              "key_id": mask(key_id)}, ensure_ascii=False), flush=True)
            return rotation.run_profile(a.profile, force=True) if a.rotate_now else rotation.DONE
    finally:
        secret = None


def edit(a):
    """Rename a profile and change its default region / output format (requirement 10). Returns an exit code."""
    def bad(msg):
        report.log(f"중단: {msg}", a.profile)
        return STOPPED
    if a.rename is not None and a.rename != a.profile:
        problem = name_problem(a.rename)
        if problem:
            return bad(f"프로파일 이름 {a.rename}을 쓸 수 없습니다({problem}).")
    if a.region is not None and a.region != "none" and not rules.REGION_RE.match(a.region):
        return bad(f"리전 형식이 아닙니다({a.region}).")
    if a.output is not None and a.output not in rules.OUTPUTS + ("none",):
        return bad(f"출력 형식이 아닙니다({a.output}).")
    rename = a.rename if a.rename not in (None, a.profile) else None
    values = {k: (None if v == "none" else v) for k, v in (("region", a.region), ("output", a.output)) if v is not None}
    if not rename and not values:
        return bad("바꿀 항목이 없습니다.")
    with Lock() as locked:
        if not locked:
            return _locked_out()
        before = awsconfig.read_config().get(a.profile, {})
        refs = awsconfig.edit(a.profile, values, rename)
        name = a.profile
        if rename:
            credentials.rename_section(a.profile, rename)
            conf = settings.load()
            if a.profile in conf["profiles"]:
                conf["profiles"][rename] = conf["profiles"].pop(a.profile)
                settings.save(conf)
            name = rename
            report.log(f"이름 변경: {a.profile} → {rename}, source_profile {refs}곳 함께 바꿈. "
                       "이 이름을 쓰는 외부 도구(Terraform, 스크립트 등)는 직접 고치세요.", rename)
        labels = {"region": "리전", "output": "출력"}
        for k, v in values.items():
            report.log(f"{labels[k]}: {before.get(k) or '기본'} → {v or '기본'}", name)
        after = awsconfig.read_config().get(name, {})
        print(json.dumps({"profile": name, "renamed_from": a.profile if rename else None, "region": after.get("region"),
                          "output": after.get("output"), "references_updated": refs}, ensure_ascii=False))
        return rotation.DONE


def delete(a):
    """Delete a key profile from this Mac, and its IAM key when asked (requirement 11). Returns an exit code."""
    refs = awsconfig.references(a.profile)
    if refs:
        more = "..." if len(refs) > 3 else ""
        report.log(f"중단: 다른 프로파일 {len(refs)}개가 {a.profile}를 source_profile로 씁니다({', '.join(refs[:3])}{more}). "
                   "그 프로파일을 먼저 지우거나 고치세요.", a.profile)
        return STOPPED
    with Lock() as locked:
        if not locked:
            return _locked_out()
        key_id = credentials.read_section(a.profile).get("aws_access_key_id", "")
        deleted = False
        if a.delete_key:
            code = _delete_iam_key(a.profile, key_id)
            if code != rotation.DONE:
                return code
            deleted = True
        credentials.remove_section(a.profile)
        awsconfig.remove(a.profile)
        conf = settings.load()
        if conf["profiles"].pop(a.profile, None) is not None:
            settings.save(conf)
        report.log(f"삭제: 이 Mac에서 프로파일을 지웠습니다(키 {mask(key_id)}, AWS 키 {'지움' if deleted else '남김'}).",
                   a.profile)
        print(json.dumps({"profile": a.profile, "key_id": mask(key_id), "iam_key_deleted": deleted}, ensure_ascii=False))
        return rotation.DONE


def _delete_iam_key(profile, key_id):
    """Untag, then delete the IAM key with its own credentials (11.5-11.7). DONE, or STOPPED/FAILED with nothing removed."""
    def stop(why):
        report.log(f"중단: {why}. AWS 키를 지우지 않았고 이 Mac에서도 지우지 않았습니다. "
                   "이 Mac에서만 지우려면 IAM 키 삭제를 끄세요.", profile)
        return STOPPED
    try:
        arn = awscli.aws(profile, "sts", "get-caller-identity")["Arn"]
    except RuntimeError as e:
        return stop(f"키로 접속할 수 없습니다({e})")
    if ":user/" not in arn:
        return stop(f"IAM 사용자 키가 아닙니다({arn})")
    user = arn.rsplit("/", 1)[-1]
    try:
        keys = [k["AccessKeyId"] for k in
                awscli.aws(profile, "iam", "list-access-keys", "--user-name", user)["AccessKeyMetadata"]]
    except RuntimeError as e:
        return stop(f"키 목록을 읽지 못했습니다({e})")
    if key_id not in keys:
        return stop(f"이 키({mask(key_id)})가 IAM 사용자 {user}의 키 목록에 없습니다")
    # the key's description tag; the tool's user tags too when this was the user's only key
    drop = [key_id] + (["ManageBy", "AccessKey-CreateDate", "AccessKey-ExpireDate"] if len(keys) == 1 else [])
    try:  # tags first: once the key is gone its credentials cannot call IAM
        awscli.aws(profile, "iam", "untag-user", "--user-name", user, "--tag-keys", *drop)
        tags_note = "태그 지움"
    except RuntimeError as e:
        report.log(f"경고: 태그를 지우지 못했습니다({e}). 키 삭제는 계속합니다.", profile)
        tags_note = "태그는 남음"
    try:  # no deactivation first: an inactive key cannot delete itself
        awscli.aws(profile, "iam", "delete-access-key", "--user-name", user, "--access-key-id", key_id)
    except RuntimeError as e:
        report.log(f"오류: IAM 키를 지우지 못했습니다({e}). 이 Mac에서도 지우지 않았습니다.", profile)
        return rotation.FAILED
    report.log(f"IAM 키 {mask(key_id)} 삭제, {tags_note}", profile)
    return rotation.DONE
