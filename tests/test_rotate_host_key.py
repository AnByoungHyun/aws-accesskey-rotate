"""Key rotation (src/akr): files, guards, settings, rotation and auto mode, without calling AWS."""
import io
import json
import os
import re
from datetime import datetime, timedelta, timezone

import sys

import pytest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "src"))
from akr import awscli, awsconfig, cli, credentials, paths, report, status  # noqa: E402


class Tool:
    """The akr package seen as one module for the tests: reading or patching a name goes to the module that owns it,
    so ``monkeypatch.setattr(m, "aws", fake)`` replaces the AWS CLI for every module."""
    OWNERS = {
        **{name: paths for name in ("CREDENTIALS", "CONFIG", "LOG", "APP_DIR", "SETTINGS", "LOCK")},
        "aws": awscli, "time": awscli, "notify": report,
        "read_section": credentials, "read_sections": credentials, "key_profiles": credentials,
        "write_section": credentials, "read_config": awsconfig, "status": status, "main": cli,
    }

    def __getattr__(self, name):
        return getattr(self.OWNERS[name], name)

    def __setattr__(self, name, value):
        setattr(self.OWNERS[name], name, value)
OLD, NEW, OTHER = "AKIAOLD000000001", "AKIANEW000000002", "AKIAOTH000000003"
ARN = "arn:aws:iam::111111111111:user/ops/admin"
ARN2 = "arn:aws:iam::222222222222:user/trainer"
OLD_DATE = "2026-03-04T06:14:29+00:00"
ARN3 = "arn:aws:iam::333333333333:user/alice"
NEWU = "AKIANEWUSER000000004"[:20]
NEWU_SECRET = "s" * 40


@pytest.fixture
def tool(tmp_path, monkeypatch):
    m = Tool()
    p = tmp_path / "credentials"
    p.write_text("# keep me\n[default]\naws_access_key_id = AKIAOTH000000003\naws_secret_access_key = d\n\n"
                 "[ops-admin]\naws_access_key_id = AKIAOLD000000001\naws_secret_access_key = old\nregion = x\n\n"
                 "[no-key]\nregion = y\n")
    app = tmp_path / "app"
    cfg = tmp_path / "config"
    cfg.write_text("# my config\n[default]\nregion = ap-northeast-2\noutput = json\n\n"
                   "[profile ops-admin]\nregion = ap-northeast-2\noutput = json\n\n"
                   "[profile role-a]\nrole_arn = arn:aws:iam::111111111111:role/A\nsource_profile = ops-admin\nregion = us-east-1\n\n"
                   "; second role\n[profile role-b]\nsource_profile = ops-admin\nrole_arn = arn:aws:iam::111111111111:role/B\n\n"
                   "[sso-session corp]\nsso_region = us-east-1\n")
    os.chmod(cfg, 0o640)
    monkeypatch.setattr(m, "CONFIG", str(cfg))
    monkeypatch.setattr(m, "CREDENTIALS", str(p))
    monkeypatch.setattr(m, "LOG", str(tmp_path / "log"))
    monkeypatch.setattr(m, "APP_DIR", str(app))
    monkeypatch.setattr(m, "SETTINGS", str(app / "settings.json"))
    monkeypatch.setattr(m, "LOCK", str(app / "rotate.lock"))
    monkeypatch.setattr(m.time, "sleep", lambda s: None)
    return m, p


class FakeAws:
    """IAM/STS by key: users own keys; STS works for a key that is Active, owned by a user and allowed by `works`."""

    def __init__(self, m, works=lambda key_id: True, created=OLD_DATE):
        self.m, self.works, self.created, self.calls = m, works, created, []
        self.users = {ARN: {OLD: "Active"}, ARN2: {OTHER: "Active"}, ARN3: {NEWU: "Active"}}
        self.verify_files = []
        self.tags = {ARN: {OLD: "옛 설명", "Owner": "ops"}, ARN2: {}, ARN3: {}}  # user tags
        self.deny_tags = False
        self.deny_delete = False

    def arn_of(self, key_id):
        return next((arn for arn, keys in self.users.items() if keys.get(key_id) == "Active"), None)

    def __call__(self, profile, *args, creds_file=None):
        self.calls.append((profile, *args))
        if creds_file:  # key check before registering: read that file, not the credentials file
            self.verify_files.append(creds_file)
            assert oct(os.stat(creds_file).st_mode & 0o777) == "0o600"
            text = open(creds_file).read()
            assert NEWU_SECRET in text
        if args[:2] == ("sts", "get-caller-identity"):
            key_id = (re.search(r"aws_access_key_id = (\S+)", open(creds_file).read()).group(1) if creds_file
                      else self.m.read_section(profile)["aws_access_key_id"])
            arn = self.arn_of(key_id)
            if not arn or not self.works(key_id):
                raise RuntimeError("aws sts: InvalidClientTokenId")
            return {"Account": arn.split(":")[4], "Arn": arn}
        op, user = args[1], args[args.index("--user-name") + 1]
        arn = next(a for a in self.users if a.endswith("/" + user))
        keys = self.users[arn]
        if op == "list-access-keys":
            return {"AccessKeyMetadata": [{"AccessKeyId": k, "Status": s, "CreateDate": self.created}
                                          for k, s in keys.items()]}
        if op == "create-access-key":
            keys[NEW] = "Active"
            return {"AccessKey": {"AccessKeyId": NEW, "SecretAccessKey": "newsecret",
                                  "CreateDate": "2026-12-10T01:30:05+00:00"}}
        if op in ("tag-user", "untag-user"):
            if self.deny_tags:
                raise RuntimeError(f"aws iam {op}: AccessDenied")
            if op == "tag-user":
                for t in json.loads(args[args.index("--tags") + 1]):
                    self.tags[arn][t["Key"]] = t["Value"]
            else:
                for k in args[args.index("--tag-keys") + 1:]:
                    self.tags[arn].pop(k, None)
            return None
        key_id = args[args.index("--access-key-id") + 1]
        if op == "update-access-key":
            keys[key_id] = args[args.index("--status") + 1]
        elif op == "delete-access-key":
            if self.deny_delete:
                raise RuntimeError("aws iam delete-access-key: AccessDenied")
            del keys[key_id]
        return None

    def ops(self, profile="ops-admin"):
        return [c[2] for c in self.calls if c[0] == profile]


def run(m, monkeypatch, fake, *argv):
    notes = []
    monkeypatch.setattr(m, "aws", fake)
    monkeypatch.setattr(m, "notify", lambda title, text: notes.append(title))
    monkeypatch.setattr("sys.argv", ["x", *argv])
    return m.main(), notes


def logged(m):
    return open(m.LOG, encoding="utf-8").read() if os.path.exists(m.LOG) else ""


# ---------- credentials file and settings ----------

def test_write_section_changes_only_that_profile(tool):
    m, p = tool
    m.write_section("ops-admin", NEW, "new")
    text = p.read_text()
    assert "# keep me" in text and OTHER in text and "region = x" in text and "[no-key]" in text
    assert m.read_section("ops-admin") == {"aws_access_key_id": NEW, "aws_secret_access_key": "new", "region": "x"}
    assert oct(os.stat(p).st_mode & 0o777) == "0o600"


def test_key_profiles_skip_sections_without_key(tool):
    m, _ = tool
    assert m.key_profiles() == ["default", "ops-admin"]


def test_configure_keeps_other_profiles_and_rejects_bad_period(tool, monkeypatch, capsys):
    m, _ = tool
    assert run(m, monkeypatch, FakeAws(m), "--profile", "default", "--configure", "--period", "7")[0] == 0
    assert run(m, monkeypatch, FakeAws(m), "--profile", "ops-admin", "--configure", "--auto", "on")[0] == 0
    saved = json.load(open(m.SETTINGS))
    assert saved["profiles"] == {"default": {"auto": False, "period_days": 7},
                                 "ops-admin": {"auto": True, "period_days": 30}}
    assert "AKIA" not in json.dumps(saved)
    with pytest.raises(SystemExit) as e:
        run(m, monkeypatch, FakeAws(m), "--profile", "ops-admin", "--configure", "--period", "90")
    assert e.value.code == 2 and json.load(open(m.SETTINGS)) == saved
    assert "[ops-admin] 설정: 자동 교체 켜짐, 주기 30일" in logged(m)


def test_unknown_profile_stops(tool, monkeypatch):
    m, _ = tool
    assert run(m, monkeypatch, FakeAws(m), "--profile", "no-key", "--force")[0] == 2
    assert "키 프로파일 no-key이 credentials 파일에 없습니다" in logged(m)


# ---------- status, list and guards ----------

def test_list_json_is_masked_and_not_logged(tool, monkeypatch, capsys):
    m, _ = tool
    assert run(m, monkeypatch, FakeAws(m), "--list", "--json")[0] == 0
    data = json.loads(capsys.readouterr().out)
    by = {i["profile"]: i for i in data["profiles"]}
    assert list(by) == ["default", "ops-admin"] and data["periods"] == [1, 7, 15, 30]
    h = by["ops-admin"]
    assert h["key_id"] == "AKIA****0001" and h["user"] == "admin" and h["account"] == "111111111111"
    assert h["age_days"] > 200 and h["due"] is True and h["auto"] is False and h["period_days"] == 30
    assert by["default"]["arn"] == ARN2
    text = json.dumps(data)
    assert OLD not in text and OTHER not in text and "secret" not in text
    assert not os.path.exists(m.LOG)


@pytest.mark.parametrize("setup, problem, message", [
    (lambda f, p: f.users[ARN].update({OLD: "Inactive"}), "sts", "키로 접속할 수 없습니다"),
    (lambda f, p: f.users.update({"arn:aws:iam::111111111111:root": f.users.pop(ARN)}), "not_user", "IAM 사용자 키가 아닙니다"),
    (lambda f, p: f.users[ARN].update({NEW: "Inactive"}), "keys", "키가 2개이거나"),
    (lambda f, p: p.write_text("[ops-admin]\naws_access_key_id = AKIAOLD000000001\n"), "credentials", "aws_secret_access_key 줄이 없습니다"),
    (lambda f, p: p.write_text(p.read_text().replace(OTHER, OLD)), "shared", "같은 키를 다른 프로파일(default)도 씁니다"),
])
def test_guards_stop_rotation(tool, monkeypatch, capsys, setup, problem, message):
    m, p = tool
    fake = FakeAws(m)
    setup(fake, p)
    code, notes = run(m, monkeypatch, fake, "--profile", "ops-admin", "--force")
    assert code == 2 and notes == ["AWS 액세스 키 교체 중단"] and "create-access-key" not in fake.ops()
    assert f"[ops-admin] 중단: " in logged(m) and message in logged(m)
    capsys.readouterr()
    run(m, monkeypatch, fake, "--profile", "ops-admin", "--json")
    info = json.loads(capsys.readouterr().out)
    assert info["problem"] == problem and message in info["message"] and "age_days" not in info


def test_due_uses_one_hour_margin(tool):
    m, _ = tool
    now = datetime(2026, 12, 10, 1, 30, tzinfo=timezone.utc)
    settings = {"version": 1, "profiles": {"ops-admin": {"auto": True, "period_days": 1}}}
    for minutes_before, due in ((30, True), (120, False)):  # created (1 day - x) before now
        created = (now - timedelta(days=1) + timedelta(minutes=minutes_before)).isoformat()
        m.aws = FakeAws(m, created=created)
        info, _ = m.status("ops-admin", conf=settings, now=now)
        assert info["due"] is due, minutes_before


# ---------- rotation ----------

def test_rotation_order_and_logs(tool, monkeypatch, capsys):
    m, p = tool
    fake = FakeAws(m)
    code, notes = run(m, monkeypatch, fake, "--profile", "ops-admin", "--force")
    assert code == 0 and notes == ["AWS 액세스 키 교체 완료"]
    assert fake.ops() == ["get-caller-identity", "list-access-keys", "create-access-key", "get-caller-identity",
                          "update-access-key", "get-caller-identity", "delete-access-key", "tag-user", "untag-user"]
    assert fake.users[ARN] == {NEW: "Active"} and fake.users[ARN2] == {OTHER: "Active"}
    assert m.read_section("ops-admin")["aws_access_key_id"] == NEW
    assert m.read_section("default")["aws_access_key_id"] == OTHER
    log = logged(m)
    order = ["[ops-admin] 현재 키 AKIA****0001", "[ops-admin] 새 키 AKIA****0002 만듦", "[ops-admin] 새 키로 접속 확인",
             "[ops-admin] 태그 붙임: ", "[ops-admin] 옛 키 AKIA****0001 비활성화 후 삭제. 교체 완료"]
    assert [log.index(t) for t in order] == sorted(log.index(t) for t in order)
    for text in (log, capsys.readouterr().out):  # secrets and full key IDs never leave the credentials file
        assert "newsecret" not in text and NEW not in text and OLD not in text


def test_rollback_when_new_key_does_not_work(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m, works=lambda key_id: key_id != NEW)
    code, notes = run(m, monkeypatch, fake, "--profile", "ops-admin", "--force")
    assert code == 1 and notes == ["AWS 액세스 키 교체 실패"]
    assert m.read_section("ops-admin") == {"aws_access_key_id": OLD, "aws_secret_access_key": "old", "region": "x"}
    assert fake.users[ARN] == {OLD: "Active"} and "update-access-key" not in fake.ops()
    assert "[ops-admin] 실패, 옛 키로 되돌림" in logged(m)


def test_keeps_both_keys_when_rollback_write_fails(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m, works=lambda key_id: key_id != NEW)
    real_write, writes = m.write_section, []

    def write(profile, key_id, secret):  # first write (new key) works, the rollback write fails
        writes.append(key_id)
        if len(writes) > 1:
            raise OSError("disk full")
        real_write(profile, key_id, secret)

    monkeypatch.setattr(m, "write_section", write)
    code, notes = run(m, monkeypatch, fake, "--profile", "ops-admin", "--force")
    assert code == 1 and notes == ["AWS 액세스 키 교체 실패"]
    assert fake.users[ARN] == {OLD: "Active", NEW: "Active"}
    assert not {"delete-access-key", "update-access-key"} & set(fake.ops())
    assert "실패, 옛 키로 되돌리지 못함: disk full" in logged(m)


def test_lock_stops_second_rotation(tool, monkeypatch):
    m, _ = tool
    import fcntl
    os.makedirs(m.APP_DIR)
    with open(m.LOCK, "w") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        code, _ = run(m, monkeypatch, FakeAws(m), "--profile", "ops-admin", "--force")
    assert code == 2 and "다른 교체가 진행 중입니다" in logged(m)


# ---------- auto mode (launchd) ----------

def test_auto_rotates_only_due_profiles_with_auto_on(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m)
    run(m, monkeypatch, fake, "--profile", "ops-admin", "--configure", "--auto", "on", "--period", "30")
    code, notes = run(m, monkeypatch, fake, "--max-age-days", "90")  # the old launchd arguments still work
    assert code == 0 and notes == ["AWS 액세스 키 교체 완료"]
    assert "create-access-key" in fake.ops("ops-admin") and fake.ops("default") == []
    # now the new key is young: the next run logs the due date and changes nothing
    fake.created = datetime.now(timezone.utc).isoformat()
    code, notes = run(m, monkeypatch, fake, "--auto")
    assert code == 0 and notes == [] and "[ops-admin] 교체하지 않음 (교체 예정 " in logged(m)


def test_auto_continues_after_a_stopped_profile(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m)
    fake.users[ARN2][NEW.replace("NEW", "XTR")] = "Active"  # default's user has two keys -> stop
    for name in ("default", "ops-admin"):
        run(m, monkeypatch, fake, "--profile", name, "--configure", "--auto", "on")
    code, notes = run(m, monkeypatch, fake)
    assert code == 2 and notes == ["AWS 액세스 키 교체 중단", "AWS 액세스 키 교체 완료"]
    assert fake.users[ARN] == {NEW: "Active"}


def test_auto_without_managed_profiles(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m)
    assert run(m, monkeypatch, fake, "--auto")[0] == 0 and fake.calls == []
    assert "자동 교체가 켜진 프로파일이 없습니다" in logged(m)


# ---------- user tags (requirement 8) ----------

def test_rotation_tags_user_and_moves_description(tool, monkeypatch, capsys):
    m, _ = tool
    import re
    fake = FakeAws(m)
    run(m, monkeypatch, fake, "--profile", "ops-admin", "--configure", "--period", "30")
    code, _ = run(m, monkeypatch, fake, "--profile", "ops-admin", "--force")
    assert code == 0
    tags = fake.tags[ARN]
    created = datetime(2026, 12, 10, 1, 30, 5, tzinfo=timezone.utc).astimezone()
    expire = created + timedelta(days=30)
    assert tags["ManageBy"] == "AccessKey-Rotate" and tags["Owner"] == "ops"  # other tags kept
    assert tags["AccessKey-CreateDate"] == f"{created:%Y-%m-%d}" and tags["AccessKey-ExpireDate"] == f"{expire:%Y-%m-%d}"
    desc = tags[NEW]
    assert desc == (f"Rotate 프로그램에 의해 {created.year}년 {created.month}월 {created.day}일 {created:%H:%M}에 수동으로 "
                    f"교체되었으며 만료일은 {expire.year}년 {expire.month}월 {expire.day}일 입니다.")
    assert OLD not in tags  # the old key's description is gone
    for v in tags.values():  # IAM tag value rules: letters, digits, spaces, _ . : / = + - @ ; at most 256
        assert re.fullmatch(r"[\w\s.:/=+\-@]*", v) and len(v) <= 256 and "," not in v
    assert NEW not in logged(m) and "newsecret" not in logged(m) + capsys.readouterr().out


def test_auto_rotation_says_auto_in_description(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m)
    run(m, monkeypatch, fake, "--profile", "ops-admin", "--configure", "--auto", "on", "--period", "7")
    assert run(m, monkeypatch, fake, "--auto")[0] == 0
    assert "에 자동으로 교체되었으며" in fake.tags[ARN][NEW]


def test_tag_failure_is_only_a_warning(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m)
    fake.deny_tags = True
    code, notes = run(m, monkeypatch, fake, "--profile", "ops-admin", "--force")
    assert code == 0 and notes == ["AWS 액세스 키 교체 완료"] and fake.users[ARN] == {NEW: "Active"}
    warn = [l for l in logged(m).splitlines() if "경고: 태그를 붙이지 못했습니다" in l]
    assert len(warn) == 1 and not any(w in warn[0] for w in ("실패", "중단", "오류"))  # the app must not read it as failure
    assert logged(m).rstrip().endswith("교체 완료")


def test_tag_command_tags_current_key_without_rotating(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m)
    assert run(m, monkeypatch, fake, "--profile", "ops-admin", "--tag")[0] == 0
    assert "create-access-key" not in fake.ops() and fake.users[ARN] == {OLD: "Active"}
    desc = fake.tags[ARN][OLD]
    assert desc.startswith("Rotate 프로그램에 의해 2026년 3월 4일 ") and "에 교체되었으며 만료일은 2026년 4월 3일 입니다." in desc
    assert fake.tags[ARN]["AccessKey-ExpireDate"] == "2026-04-03"


# ---------- register a new profile (requirement 9) ----------

def add(m, monkeypatch, fake, name, *flags, key=NEWU, secret=NEWU_SECRET):
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps({"aws_access_key_id": key, "aws_secret_access_key": secret})))
    return run(m, monkeypatch, fake, "--profile", name, "--add", *flags)


def snapshot(m):
    return open(m.CREDENTIALS).read(), open(m.CONFIG).read(), (open(m.SETTINGS).read() if os.path.exists(m.SETTINGS) else "")


def test_add_registers_profile_without_leaking_secret(tool, monkeypatch, capsys):
    m, p = tool
    fake = FakeAws(m)
    code, notes = add(m, monkeypatch, fake, "alice", "--region", "us-east-1", "--output", "table", "--period", "7",
                      "--auto", "on")
    out = capsys.readouterr().out
    assert code == 0 and notes == []
    assert m.read_section("alice") == {"aws_access_key_id": NEWU, "aws_secret_access_key": NEWU_SECRET}
    assert m.read_section("ops-admin")["aws_access_key_id"] == OLD  # other sections kept
    assert oct(os.stat(p).st_mode & 0o777) == "0o600"
    assert m.read_config()["alice"] == {"region": "us-east-1", "output": "table"}
    assert "# my config" in open(m.CONFIG).read() and oct(os.stat(m.CONFIG).st_mode & 0o777) == "0o640"
    assert json.load(open(m.SETTINGS))["profiles"]["alice"] == {"auto": True, "period_days": 7}
    assert json.loads([l for l in out.splitlines() if l.startswith("{")][-1]) == {
        "profile": "alice", "account": "333333333333", "user": "alice", "key_id": "AKIA****0004"}
    assert "[alice] 등록: 계정 333333333333, IAM 사용자 alice, 키 AKIA****0004, 리전 us-east-1, 출력 table" in logged(m)
    assert fake.verify_files and not any(os.path.exists(f) for f in fake.verify_files)  # temp file removed
    assert not [f for f in os.listdir(m.APP_DIR) if f.startswith(".verify.")]
    for text in (out, logged(m), open(m.SETTINGS).read(), open(m.CONFIG).read()):
        assert NEWU_SECRET not in text and NEWU not in text


def test_add_then_rotate_now(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m)
    code, notes = add(m, monkeypatch, fake, "alice", "--rotate-now")
    assert code == 0 and notes == ["AWS 액세스 키 교체 완료"]
    assert m.read_section("alice")["aws_access_key_id"] == NEW and fake.users[ARN3] == {NEW: "Active"}
    assert "에 수동으로 교체되었으며" in fake.tags[ARN3][NEW]
    assert json.load(open(m.SETTINGS))["profiles"]["alice"] == {"auto": False, "period_days": 30}  # defaults


@pytest.mark.parametrize("name, key, secret, setup, message", [
    ("bad name", NEWU, NEWU_SECRET, None, "프로파일 이름 bad name을 쓸 수 없습니다"),
    ("role-a", NEWU, NEWU_SECRET, None, "이미 있는 프로파일입니다"),          # only in config
    ("alice", "ASIATEMPKEY000000001", NEWU_SECRET, None, "장기 액세스 키 형식이 아닙니다"),
    ("alice", NEWU, "short", None, "장기 액세스 키 형식이 아닙니다"),
    ("alice", NEWU, NEWU_SECRET, lambda f: f.users[ARN3].update({"AKIAEXTRAKEY00000005": "Active"}), "키가 2개이거나"),
    ("alice", NEWU, NEWU_SECRET, lambda f: f.users[ARN3].update({NEWU: "Inactive"}), "키로 접속할 수 없습니다"),
])
def test_add_refuses_and_changes_nothing(tool, monkeypatch, name, key, secret, setup, message):
    m, _ = tool
    fake = FakeAws(m)
    if setup:
        setup(fake)
    before = snapshot(m)
    code, _ = add(m, monkeypatch, fake, name, key=key, secret=secret)
    assert code == 2 and message in logged(m) and snapshot(m) == before
    assert "create-access-key" not in [c[1] for c in fake.calls if len(c) > 1]
    if os.path.exists(m.APP_DIR):
        assert not [f for f in os.listdir(m.APP_DIR) if f.startswith(".verify.")]


# ---------- edit a profile (requirement 10) ----------

def test_edit_region_and_output_keep_the_rest(tool, monkeypatch, capsys):
    m, _ = tool
    code, _ = run(m, monkeypatch, FakeAws(m), "--profile", "ops-admin", "--edit", "--region", "us-west-2", "--output", "none")
    info = json.loads(capsys.readouterr().out.strip().splitlines()[-1])
    assert code == 0 and info == {"profile": "ops-admin", "renamed_from": None, "region": "us-west-2", "output": None,
                                  "references_updated": 0}
    cfg = m.read_config()
    assert cfg["ops-admin"] == {"region": "us-west-2"} and cfg["default"] == {"region": "ap-northeast-2", "output": "json"}
    text = open(m.CONFIG).read()
    assert "# my config" in text and "; second role" in text and "[sso-session corp]" in text
    assert oct(os.stat(m.CONFIG).st_mode & 0o777) == "0o640"
    assert "[ops-admin] 리전: ap-northeast-2 → us-west-2" in logged(m) and "[ops-admin] 출력: json → 기본" in logged(m)


def test_edit_adds_config_section_when_missing(tool, monkeypatch):
    m, _ = tool  # "default" exists in credentials; remove it from config first
    assert run(m, monkeypatch, FakeAws(m), "--profile", "default", "--edit", "--region", "none", "--output", "none")[0] == 0
    assert m.read_config()["default"] == {}
    assert run(m, monkeypatch, FakeAws(m), "--profile", "default", "--edit", "--output", "yaml")[0] == 0
    assert m.read_config()["default"] == {"output": "yaml"}


def test_rename_updates_credentials_config_settings_and_references(tool, monkeypatch, capsys):
    m, p = tool
    run(m, monkeypatch, FakeAws(m), "--profile", "ops-admin", "--configure", "--auto", "on", "--period", "7")
    capsys.readouterr()
    code, _ = run(m, monkeypatch, FakeAws(m), "--profile", "ops-admin", "--edit", "--rename", "ops-main")
    info = json.loads(capsys.readouterr().out.strip().splitlines()[-1])
    assert code == 0 and info["profile"] == "ops-main" and info["renamed_from"] == "ops-admin" and info["references_updated"] == 2
    assert "ops-main" in m.read_sections() and "ops-admin" not in m.read_sections()
    assert m.read_section("ops-main")["aws_access_key_id"] == OLD
    cfg = m.read_config()
    assert cfg["ops-main"] == {"region": "ap-northeast-2", "output": "json"} and "ops-admin" not in cfg
    assert cfg["role-a"]["source_profile"] == "ops-main" and cfg["role-b"]["source_profile"] == "ops-main"
    assert json.load(open(m.SETTINGS))["profiles"] == {"ops-main": {"auto": True, "period_days": 7}}
    assert "[ops-main] 이름 변경: ops-admin → ops-main, source_profile 2곳 함께 바꿈" in logged(m)
    assert oct(os.stat(p).st_mode & 0o777) == "0o600" and "# keep me" in p.read_text()


def test_rename_default_uses_profile_header_and_back(tool, monkeypatch):
    m, _ = tool
    assert run(m, monkeypatch, FakeAws(m), "--profile", "default", "--edit", "--rename", "old-default")[0] == 0
    assert "[profile old-default]" in open(m.CONFIG).read() and "[default]" not in open(m.CONFIG).read()
    assert run(m, monkeypatch, FakeAws(m), "--profile", "old-default", "--edit", "--rename", "default")[0] == 0
    assert "[default]" in open(m.CONFIG).read() and "[profile default]" not in open(m.CONFIG).read()


@pytest.mark.parametrize("flags, message", [
    (("--rename", "default"), "이미 있는 프로파일입니다"),
    (("--rename", "role-b"), "이미 있는 프로파일입니다"),
    (("--rename", "has space"), "쓸 수 없습니다"),
    (("--region", "seoul"), "리전 형식이 아닙니다"),
    (("--output", "xml"), "출력 형식이 아닙니다"),
    ((), "바꿀 항목이 없습니다"),
])
def test_edit_refuses_and_changes_nothing(tool, monkeypatch, flags, message):
    m, _ = tool
    before = snapshot(m)
    assert run(m, monkeypatch, FakeAws(m), "--profile", "ops-admin", "--edit", *flags)[0] == 2
    assert message in logged(m) and snapshot(m) == before


def test_edit_waits_for_no_rotation(tool, monkeypatch):
    m, _ = tool
    import fcntl
    os.makedirs(m.APP_DIR)
    before = snapshot(m)
    with open(m.LOCK, "w") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        assert run(m, monkeypatch, FakeAws(m), "--profile", "ops-admin", "--edit", "--region", "us-east-1")[0] == 2
    assert "다른 교체가 진행 중입니다" in logged(m) and snapshot(m) == before


def test_list_json_has_region_output_and_references(tool, monkeypatch, capsys):
    m, _ = tool
    run(m, monkeypatch, FakeAws(m), "--list", "--json")
    by = {i["profile"]: i for i in json.loads(capsys.readouterr().out)["profiles"]}
    assert by["ops-admin"]["region"] == "ap-northeast-2" and by["ops-admin"]["output"] == "json"
    assert by["ops-admin"]["referenced_by"] == ["role-a", "role-b"] and by["default"]["referenced_by"] == []


def test_add_refuses_a_key_already_registered(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m)
    assert add(m, monkeypatch, fake, "alice")[0] == 0
    before = snapshot(m)
    assert add(m, monkeypatch, fake, "bob")[0] == 2
    assert "이 키는 이미 프로파일 alice에 등록돼 있습니다" in logged(m) and snapshot(m) == before


# ---------- delete (requirement 11) ----------

def test_delete_on_this_mac_only_keeps_the_rest(tool, monkeypatch, capsys):
    m, p = tool
    fake = FakeAws(m)
    assert add(m, monkeypatch, fake, "alice", "--region", "us-east-1", "--auto", "on")[0] == 0
    os.chmod(m.CONFIG, 0o640)
    capsys.readouterr()
    code, _ = run(m, monkeypatch, fake, "--profile", "alice", "--delete")
    assert code == 0
    creds = open(m.CREDENTIALS).read()
    assert "[alice]" not in creds and NEWU not in creds and NEWU_SECRET not in creds
    assert "# keep me" in creds and "[ops-admin]" in creds and "aws_secret_access_key = old" in creds
    assert oct(os.stat(m.CREDENTIALS).st_mode & 0o777) == "0o600"
    cfg = open(m.CONFIG).read()
    assert "[profile alice]" not in cfg and cfg.endswith("[sso-session corp]\nsso_region = us-east-1\n")
    assert "# my config" in cfg and "; second role" in cfg and "[sso-session corp]" in cfg
    assert oct(os.stat(m.CONFIG).st_mode & 0o777) == "0o640"
    assert "alice" not in json.load(open(m.SETTINGS))["profiles"]
    assert NEWU in fake.users[ARN3] and "delete-access-key" not in fake.ops("alice")
    out = json.loads(capsys.readouterr().out.strip().splitlines()[-1])
    assert out == {"profile": "alice", "key_id": "AKIA****0004", "iam_key_deleted": False}
    assert "[alice] 삭제: 이 Mac에서 프로파일을 지웠습니다(키 AKIA****0004, AWS 키 남김)." in logged(m)
    assert NEWU not in logged(m) and NEWU_SECRET not in logged(m)


def test_delete_with_iam_key_removes_key_and_tool_tags(tool, monkeypatch, capsys):
    m, _ = tool
    fake = FakeAws(m)
    fake.tags[ARN].update({"ManageBy": "AccessKey-Rotate", "AccessKey-CreateDate": "x", "AccessKey-ExpireDate": "y"})
    monkeypatch.setattr(m, "read_config", lambda: {})  # no role profile refers to ops-admin in this test
    code, _ = run(m, monkeypatch, fake, "--profile", "ops-admin", "--delete", "--delete-key")
    assert code == 0
    assert fake.users[ARN] == {} and fake.tags[ARN] == {"Owner": "ops"}
    ops = fake.ops()
    assert "update-access-key" not in ops and ops.index("untag-user") < ops.index("delete-access-key")
    assert "[ops-admin]" not in open(m.CREDENTIALS).read()
    assert "IAM 키 AKIA****0001 삭제, 태그 지움" in logged(m) and "AWS 키 지움" in logged(m)
    assert json.loads(capsys.readouterr().out.strip().splitlines()[-1])["iam_key_deleted"] is True


def test_delete_key_keeps_user_tags_when_user_has_another_key(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m)
    fake.users[ARN][NEW] = "Active"
    fake.tags[ARN].update({"ManageBy": "AccessKey-Rotate", NEW: "다른 키 설명"})
    monkeypatch.setattr(m, "read_config", lambda: {})
    assert run(m, monkeypatch, fake, "--profile", "ops-admin", "--delete", "--delete-key")[0] == 0
    assert fake.users[ARN] == {NEW: "Active"}
    assert fake.tags[ARN] == {"Owner": "ops", "ManageBy": "AccessKey-Rotate", NEW: "다른 키 설명"}


def test_delete_refuses_a_referenced_profile(tool, monkeypatch):
    m, _ = tool
    before = snapshot(m)
    assert run(m, monkeypatch, FakeAws(m), "--profile", "ops-admin", "--delete")[0] == 2
    assert "다른 프로파일 2개가 ops-admin를 source_profile로 씁니다(role-a, role-b)" in logged(m)
    assert snapshot(m) == before


@pytest.mark.parametrize("setup, message", [
    (lambda f: setattr(f, "works", lambda k: False), "키로 접속할 수 없습니다"),
    (lambda f: f.users[ARN2].clear() or f.users[ARN2].update({"AKIAZZZ000000009": "Active"}), "키 목록에 없습니다"),
])
def test_delete_key_refuses_when_key_cannot_be_checked(tool, monkeypatch, setup, message):
    m, _ = tool
    fake = FakeAws(m)
    setup(fake)
    if message == "키 목록에 없습니다":  # STS answers for the file's key, but IAM no longer lists it
        fake.arn_of = lambda key_id: ARN2
    before = snapshot(m)
    assert run(m, monkeypatch, fake, "--profile", "default", "--delete", "--delete-key")[0] == 2
    assert message in logged(m) and "이 Mac에서도 지우지 않았습니다" in logged(m) and snapshot(m) == before
    assert "delete-access-key" not in fake.ops("default")


def test_delete_key_failure_changes_no_file(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m)
    fake.deny_delete = True
    before = snapshot(m)
    assert run(m, monkeypatch, fake, "--profile", "default", "--delete", "--delete-key")[0] == 1
    assert "오류: IAM 키를 지우지 못했습니다" in logged(m) and snapshot(m) == before
    assert OTHER in fake.users[ARN2]


def test_delete_default_profile_only_this_mac(tool, monkeypatch):
    m, _ = tool
    fake = FakeAws(m, works=lambda k: False)  # a dead key can still be removed from this Mac
    assert run(m, monkeypatch, fake, "--profile", "default", "--delete")[0] == 0
    assert "[default]" not in open(m.CREDENTIALS).read()
    cfg = open(m.CONFIG).read()
    assert "[default]" not in cfg and "[profile ops-admin]\nregion = ap-northeast-2" in cfg and "# my config" in cfg
    assert fake.calls == []


def test_delete_unknown_profile_and_lock(tool, monkeypatch):
    m, _ = tool
    import fcntl
    before = snapshot(m)
    assert run(m, monkeypatch, FakeAws(m), "--profile", "no-key", "--delete")[0] == 2
    os.makedirs(m.APP_DIR)
    with open(m.LOCK, "w") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        assert run(m, monkeypatch, FakeAws(m), "--profile", "default", "--delete")[0] == 2
    assert "다른 교체가 진행 중입니다" in logged(m) and snapshot(m) == before


# ---------- check time (requirement 12) ----------

def test_check_time_saved_listed_and_keeps_profiles(tool, monkeypatch, capsys):
    m, _ = tool
    fake = FakeAws(m)
    run(m, monkeypatch, fake, "--profile", "ops-admin", "--configure", "--auto", "on", "--period", "7")
    run(m, monkeypatch, fake, "--list", "--json")
    assert json.loads(capsys.readouterr().out.strip().splitlines()[-1])["check_time"] == "10:30"  # default
    assert run(m, monkeypatch, fake, "--check-time", "09:15")[0] == 0
    assert json.loads(capsys.readouterr().out.strip().splitlines()[-1]) == {"check_time": "09:15"}
    saved = json.load(open(m.SETTINGS))
    assert saved["check_time"] == "09:15" and saved["profiles"]["ops-admin"] == {"auto": True, "period_days": 7}
    assert "설정: 확인 시간 09:15" in logged(m)
    run(m, monkeypatch, fake, "--list", "--json")
    assert json.loads(capsys.readouterr().out.strip().splitlines()[-1])["check_time"] == "09:15"
    assert fake.calls[-1][1:3] != ("iam", "create-access-key")


@pytest.mark.parametrize("value", ["9:15", "10:20", "24:00", "10:30:00", "ab:cd"])
def test_check_time_rejects_bad_values(tool, monkeypatch, value):
    m, _ = tool
    with pytest.raises(SystemExit) as e:
        run(m, monkeypatch, FakeAws(m), "--check-time", value)
    assert e.value.code == 2 and not os.path.exists(m.SETTINGS)

