"""Command line. Each command is one handler; ``main`` parses the arguments, checks them and picks the handler.

  --list [--json]                       all key profiles (no change)
  --profile P --check | --json          one profile (no change)
  --profile P --force                   rotate one profile now
  --profile P --configure [--auto on|off] [--period 1|7|15|30]
  --profile P --tag                     tag the current key without rotating
  --profile P --add [--region R] [--output O] [--period N] [--auto on|off] [--rotate-now]   key JSON on stdin only
  --profile P --edit [--rename N] [--region R|none] [--output O|none]
  --profile P --delete [--delete-key]
  --check-time HH:MM                    daily check time (the app registers launchd)
  [--auto]                              launchd: rotate due profiles with auto on
"""
import argparse
import json
from datetime import datetime

from . import credentials, profiles, report, rotation, rules, settings, status, tags
from .lock import Lock

DONE, FAILED, STOPPED = rotation.DONE, rotation.FAILED, rotation.STOPPED


def parser():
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
    p.add_argument("--period", type=int, choices=rules.PERIODS, help="교체 주기(일), --configure와 함께")
    p.add_argument("--check-time", metavar="HH:MM", help="매일 확인 시간(15분 단위). launchd 등록은 앱이 맞춤")
    p.add_argument("--max-age-days", type=int, help=argparse.SUPPRESS)  # old launchd argument, ignored
    return p


# ---------- handlers: (args) -> exit code ----------

def cmd_list(a):
    data = status.list_status()
    if a.json:
        print(json.dumps(data, ensure_ascii=False))
        return DONE
    for i in data["profiles"]:
        auto = "자동 켜짐" if i["auto"] else "자동 꺼짐"
        if i.get("problem"):
            print(f"{i['profile']}: {auto}, 주기 {i['period_days']}일, {i['message']}")
        else:
            print(f"{i['profile']}: {auto}, {status.current_line(i)}")
    return DONE


def cmd_check_time(a):
    conf = settings.load()
    conf["check_time"] = a.check_time
    settings.save(conf)
    report.log(f"설정: 확인 시간 {a.check_time}")
    print(json.dumps({"check_time": a.check_time}, ensure_ascii=False))
    return DONE


def cmd_configure(a):
    conf = settings.load()
    entry = settings.profile(conf, a.profile)
    if a.auto in ("on", "off"):
        entry["auto"] = a.auto == "on"
    if a.period:
        entry["period_days"] = a.period
    conf["profiles"][a.profile] = entry
    settings.save(conf)
    report.log(f"설정: 자동 교체 {'켜짐' if entry['auto'] else '꺼짐'}, 주기 {entry['period_days']}일", a.profile)
    print(json.dumps({"profile": a.profile, **entry}, ensure_ascii=False))
    return DONE


def cmd_json(a):  # masked key IDs and dates only; never the secret
    print(json.dumps(status.status(a.profile)[0], ensure_ascii=False))
    return DONE


def cmd_tag(a):  # tags for the current key, no rotation (requirement 8.7)
    info, key = status.status(a.profile)
    if info.get("problem"):
        report.log(info["message"], a.profile)
        return STOPPED
    created = datetime.fromisoformat(key["CreateDate"].replace("Z", "+00:00"))
    return DONE if tags.apply(a.profile, info["user"], key["AccessKeyId"], created, info["period_days"]) else FAILED


def cmd_check(a):
    info, _ = status.status(a.profile)
    if info.get("problem"):
        report.log(info["message"], a.profile)
        return STOPPED
    report.log(status.current_line(info), a.profile)
    report.log("교체하지 않음 (점검 모드)", a.profile)
    return DONE


def cmd_rotate(a):
    """--profile P [--force], or the automatic run of every profile with auto on (launchd)."""
    with Lock() as locked:
        if not locked:
            report.log("중단: 다른 교체가 진행 중입니다.")
            return STOPPED
        if a.profile is not None:
            return rotation.run_profile(a.profile, force=a.force)
        conf = settings.load()
        managed = [n for n in credentials.key_profiles() if settings.profile(conf, n)["auto"]]
        if not managed:
            report.log("자동 교체가 켜진 프로파일이 없습니다")
            return DONE
        return rotation.worst([rotation.run_profile(n, force=False) for n in managed])


# For an existing profile, the first flag that is set picks the handler; none set -> rotation.
PROFILE_COMMANDS = [
    ("edit", profiles.edit),
    ("delete", profiles.delete),
    ("configure", cmd_configure),
    ("json", cmd_json),
    ("tag", cmd_tag),
    ("check", cmd_check),
]


def main(argv=None):
    p = parser()
    a = p.parse_args(argv)
    if a.list:
        return cmd_list(a)
    if a.check_time is not None:  # one value for all profiles (requirement 12)
        if not rules.CHECK_TIME_RE.match(a.check_time):
            p.error(f"확인 시간은 HH:MM, 분은 00·15·30·45입니다: {a.check_time}")
        return cmd_check_time(a)
    if a.profile is None and (a.check or a.json or a.force or a.configure or a.tag or a.add or a.edit or a.delete):
        p.error("--check, --json, --force, --configure, --tag, --add, --edit, --delete 에는 --profile 이 필요합니다")
    if a.delete_key and not a.delete:
        p.error("--delete-key 는 --delete 와 함께 씁니다")
    if a.add:  # the profile does not exist yet (requirement 9)
        if a.region and not rules.REGION_RE.match(a.region):
            p.error(f"리전 형식이 아닙니다: {a.region}")
        if a.output and a.output not in rules.OUTPUTS:
            p.error(f"출력 형식이 아닙니다: {a.output}")
        if a.auto == "run":
            p.error("--add 에는 --auto on 또는 --auto off 를 씁니다")
        return profiles.add(a)
    if a.profile is not None and a.profile not in credentials.key_profiles():
        report.log(f"중단: 키 프로파일 {a.profile}이 credentials 파일에 없습니다.")
        return STOPPED
    if a.configure and a.auto == "run":
        p.error("--configure 에는 --auto on 또는 --auto off 를 씁니다")
    for flag, handler in PROFILE_COMMANDS:
        if getattr(a, flag):
            return handler(a)
    return cmd_rotate(a)


def run():
    """Entry point: exit with the command's code; an unexpected error is logged and notified."""
    import sys
    try:
        sys.exit(main())
    except Exception as e:  # noqa: BLE001
        report.log(f"오류: {e}")
        report.notify("AWS 액세스 키 교체 오류", "로그를 확인하세요.")
        sys.exit(1)
