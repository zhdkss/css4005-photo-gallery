"""Proves that no secret value sits in any launch template's user data.

Decodes the latest version of every ci-dias-abris-5261 launch template and compares it with
every SSM SecureString value under /<prefix>/. Prints counts only, never a value.
    python scripts/check-userdata.py > evidence/launch-template-userdata-check.txt
"""

import base64
import json
import os
import re
import subprocess  # noqa: S404 - fixed aws CLI calls, no shell

PREFIX = os.environ.get("PREFIX", "ci-dias-abris-5261")


def aws(*args: str) -> dict:
    out = subprocess.run(["aws", *args, "--output", "json"], check=True, capture_output=True, text=True)  # noqa: S603, S607
    return json.loads(out.stdout)


def main() -> None:
    params = aws("ssm", "get-parameters-by-path", "--path", f"/{PREFIX}/", "--recursive", "--with-decryption")
    secrets = [p["Value"] for p in params["Parameters"] if p["Type"] == "SecureString"]
    templates = aws("ec2", "describe-launch-templates", "--filters", f"Name=tag:Project,Values={PREFIX}")
    names = sorted(t["LaunchTemplateName"] for t in templates["LaunchTemplates"])
    n = f"{len(names)} templates, {len(secrets)} SSM SecureString values compared"
    print(f"Launch-template user-data check ({n})\n")
    for name in names:
        v = aws("ec2", "describe-launch-template-versions", "--launch-template-name", name, "--versions", "$Latest")
        b64 = v["LaunchTemplateVersions"][0]["LaunchTemplateData"].get("UserData", "")
        ud = base64.b64decode(b64).decode("utf-8", "replace") if b64 else ""
        found = sum(1 for s in secrets if s and s in ud)
        paths = sorted(set(re.findall(rf"/{re.escape(PREFIX)}/[a-z_/]+", ud)))
        print(f"{name}: {len(ud)} bytes of user-data")
        print(f"  secret values found in user-data: {found}")
        print(f"  SSM parameter paths referenced  : {', '.join(paths) or '(built from variables)'}")
        print(f"  'ssm get-parameter' calls       : {ud.count('ssm get-parameter')}\n")


if __name__ == "__main__":
    main()
