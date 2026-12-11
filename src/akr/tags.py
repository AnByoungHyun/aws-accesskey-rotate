"""IAM user tags (requirement 8). A tag error is only a warning: the key change itself is done."""
import json
from datetime import timedelta

from . import awscli, report, rules


def tag_set(key_id, created, period, mode=None):
    """User tags for a key: fixed tags plus the key description tag (key = access key ID, as the IAM console does).
    created: aware datetime of the key; mode: "자동", "수동" or None (--tag). IAM tag values allow no comma."""
    created = created.astimezone()
    expire = created + timedelta(days=period)
    how = f"{mode}으로 " if mode else ""
    desc = (f"Rotate 프로그램에 의해 {created.year}년 {created.month}월 {created.day}일 {created:%H:%M}에 {how}교체되었으며 "
            f"만료일은 {expire.year}년 {expire.month}월 {expire.day}일 입니다.")
    return {rules.TOOL_TAG[0]: rules.TOOL_TAG[1], "AccessKey-CreateDate": f"{created:%Y-%m-%d}",
            "AccessKey-ExpireDate": f"{expire:%Y-%m-%d}", key_id: desc}


def apply(profile, user, key_id, created, period, mode=None, old_key_id=None):
    """Tag the user and remove the old key's description tag. Returns False on an error (logged as a warning)."""
    tags = tag_set(key_id, created, period, mode)
    try:
        awscli.aws(profile, "iam", "tag-user", "--user-name", user,
                   "--tags", json.dumps([{"Key": k, "Value": v} for k, v in tags.items()], ensure_ascii=False))
        if old_key_id:
            awscli.aws(profile, "iam", "untag-user", "--user-name", user, "--tag-keys", old_key_id)
    except RuntimeError as e:
        report.log(f"경고: 태그를 붙이지 못했습니다({e}). 키 교체는 끝났습니다.", profile)
        return False
    report.log(f"태그 붙임: ManageBy, AccessKey-CreateDate {tags['AccessKey-CreateDate']}, "
               f"AccessKey-ExpireDate {tags['AccessKey-ExpireDate']}, 키 설명", profile)
    return True
