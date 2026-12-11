"""Fixed values, input rules and the stop messages of the guards."""
import re
from datetime import timedelta

PERIODS = (1, 7, 15, 30)
DEFAULT_PERIOD = 30
DUE_MARGIN = timedelta(hours=1)  # daily 10:30 check must not push a 1-day period to 2 days
NAME_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")         # profile names this tool creates (requirement 9.2)
KEY_ID_RE = re.compile(r"^AKIA[A-Z0-9]{16}$")            # long-term keys only (9.3)
REGION_RE = re.compile(r"^[a-z]{2}(-[a-z]+)+-\d$")      # ap-northeast-2, us-gov-west-1 (10.2)
OUTPUTS = ("json", "text", "table", "yaml", "yaml-stream")
DEFAULT_CHECK_TIME = "10:30"                                # daily launchd check (requirement 12)
CHECK_TIME_RE = re.compile(r"^([01]\d|2[0-3]):(00|15|30|45)$")  # 15-minute steps

# Stop messages per guard problem (requirements 2.1-2.6); {..} filled from status() info.
PROBLEM_TEXT = {
    "sts": "중단: 키로 접속할 수 없습니다({detail}).",
    "not_user": "중단: IAM 사용자 키가 아닙니다({arn}). IAM 사용자의 키만 교체합니다.",
    "iam": "중단: 키 목록을 읽지 못했습니다({detail}).",
    "keys": "중단: 키가 {key_count}개이거나 credentials 파일의 키와 다릅니다({key_list}). 직접 확인하세요.",
    "credentials": "중단: credentials 파일의 [{profile}]에 aws_secret_access_key 줄이 없습니다. 파일을 확인하세요.",
    "shared": "중단: 같은 키를 다른 프로파일({shared_with})도 씁니다. 한 프로파일만 남긴 뒤 교체하세요.",
}

TOOL_TAG = ("ManageBy", "AccessKey-Rotate")


def mask(key_id):
    """AKIA****ABCD: the only form a key ID is shown in."""
    return f"{key_id[:4]}****{key_id[-4:]}"
