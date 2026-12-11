"""Rotate one key profile (requirement 5).

  1. Guard (status.status): the key works, belongs to an IAM user with exactly this one key, the file has the secret
     line, and no other profile uses the same key.
  2. Create a new key; write it into that profile only (secret never printed, logged or put in argv).
  3. Check the new key with sts:GetCallerIdentity (same ARN; retries while IAM propagates).
  4. Deactivate the old key, check again, then delete the old key.
  If step 3 fails, the old key is written back and the new key is deleted.
  If writing the old key back fails too, both keys are kept (the file content is unknown) and the profile stops.
  5. Tag the IAM user; a tag error is only a warning.
"""
from datetime import datetime, timezone

from . import awscli, credentials, report, status, tags
from .rules import mask

DONE, FAILED, STOPPED = 0, 1, 2  # exit codes of one profile


def rotate(profile, info, old, mode="수동"):
    """Rotate one profile whose guards passed. Returns DONE or FAILED (rolled back or both keys kept)."""
    user, arn = info["user"], info["arn"]
    saved = credentials.read_section(profile)  # old values, kept in memory only for rollback
    new = awscli.aws(profile, "iam", "create-access-key", "--user-name", user)["AccessKey"]
    report.log(f"새 키 {mask(new['AccessKeyId'])} 만듦", profile)
    try:
        credentials.write_section(profile, new["AccessKeyId"], new["SecretAccessKey"])
        if awscli.caller_arn(profile) != arn:
            raise RuntimeError("새 키의 사용자가 다릅니다")
        report.log("새 키로 접속 확인", profile)
    except Exception as e:  # noqa: BLE001 - roll back to the old key and remove the new one
        return _roll_back(profile, user, saved, old, new, e)
    finally:
        new["SecretAccessKey"] = saved["aws_secret_access_key"] = None

    awscli.aws(profile, "iam", "update-access-key", "--user-name", user, "--access-key-id", old["AccessKeyId"],
               "--status", "Inactive")
    awscli.caller_arn(profile)
    awscli.aws(profile, "iam", "delete-access-key", "--user-name", user, "--access-key-id", old["AccessKeyId"])
    created = new.get("CreateDate")
    created = datetime.fromisoformat(created.replace("Z", "+00:00")) if created else datetime.now(timezone.utc)
    tags.apply(profile, user, new["AccessKeyId"], created, info["period_days"], mode, old_key_id=old["AccessKeyId"])
    report.log(f"옛 키 {mask(old['AccessKeyId'])} 비활성화 후 삭제. 교체 완료", profile)
    report.notify("AWS 액세스 키 교체 완료", f"{profile}: 새 키 {mask(new['AccessKeyId'])}")
    return DONE


def _roll_back(profile, user, saved, old, new, cause):
    try:
        credentials.write_section(profile, saved["aws_access_key_id"], saved["aws_secret_access_key"])
    except Exception as e2:  # noqa: BLE001 - file content unknown: keep both keys, delete nothing
        report.log(f"실패, 옛 키로 되돌리지 못함: {e2} (원인: {cause}). 옛 키 {mask(old['AccessKeyId'])}와 "
                   f"새 키 {mask(new['AccessKeyId'])}를 모두 남겼습니다. credentials 파일을 확인하세요.", profile)
        report.notify("AWS 액세스 키 교체 실패", f"{profile}: 옛 키로 되돌리지 못했습니다. 로그를 확인하세요.")
        return FAILED
    try:
        awscli.aws(profile, "iam", "delete-access-key", "--user-name", user, "--access-key-id", new["AccessKeyId"])
    except RuntimeError as e2:
        report.log(f"새 키 삭제 실패: {e2}", profile)
    report.log(f"실패, 옛 키로 되돌림: {cause}", profile)
    report.notify("AWS 액세스 키 교체 실패", f"{profile}: 옛 키로 되돌렸습니다. 로그를 확인하세요.")
    return FAILED


def run_profile(profile, force):
    """Guard, decide and rotate one profile. Returns DONE (done or not due), FAILED or STOPPED (a guard)."""
    try:
        info, old = status.status(profile)
        if info.get("problem"):
            report.log(info["message"], profile)
            report.notify("AWS 액세스 키 교체 중단", f"{profile}: 키 상태를 확인하세요. 로그를 보세요.")
            return STOPPED
        report.log(status.current_line(info), profile)
        if not force and not info["due"]:
            due = datetime.fromisoformat(info["due_at"]).astimezone().strftime("%Y-%m-%d %H:%M")
            report.log(f"교체하지 않음 (교체 예정 {due})", profile)
            return DONE
        return rotate(profile, info, old, mode="수동" if force else "자동")
    except Exception as e:  # noqa: BLE001 - one profile's error must not stop the others
        report.log(f"오류: {e}", profile)
        report.notify("AWS 액세스 키 교체 오류", f"{profile}: 로그를 확인하세요.")
        return FAILED


def worst(codes):
    """FAILED if any failed, else STOPPED if any stopped, else DONE (requirement 4.5)."""
    return FAILED if FAILED in codes else STOPPED if STOPPED in codes else DONE
