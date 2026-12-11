"""The AWS CLI (launchd has a short PATH, so it is looked up in the usual places)."""
import json
import os
import subprocess
import time

AWS = next((p for p in ("/usr/local/bin/aws", "/opt/homebrew/bin/aws", "/usr/local/aws-cli/aws") if os.path.exists(p)), "aws")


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


def caller_arn(profile, tries=12):
    """sts:GetCallerIdentity with the profile as written now; a new key takes a few seconds to work."""
    for i in range(tries):
        try:
            return aws(profile, "sts", "get-caller-identity")["Arn"]
        except RuntimeError:
            if i == tries - 1:
                raise
            time.sleep(5)
