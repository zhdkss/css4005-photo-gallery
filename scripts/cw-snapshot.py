#!/usr/bin/env python3
"""Render the CloudWatch dashboard widgets and alarm graphs to PNG files.

Uses CloudWatch's own renderer (GetMetricWidgetImage), so the images are what
the console would draw for the same widget, without opening the console:

    python3 scripts/cw-snapshot.py [--hours 3] [--out evidence/screenshots]

Needs only the AWS CLI with credentials; no boto3. Log-insights widgets
cannot be rendered by this API and are skipped.
"""
import argparse
import base64
import json
import os
import re
import subprocess
import sys

PREFIX = os.environ.get("PREFIX", "ci-dias-abris-5261")


def aws(*args):
    out = subprocess.run(["aws", *args, "--output", "json"], check=True,
                         capture_output=True, text=True).stdout
    return json.loads(out) if out.strip() else {}


def render(widget, path):
    data = aws("cloudwatch", "get-metric-widget-image",
               "--metric-widget", json.dumps(widget))
    with open(path, "wb") as f:
        f.write(base64.b64decode(data["MetricWidgetImage"]))
    print("wrote", path)


def slug(text):
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")[:60]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--hours", type=float, default=3)
    ap.add_argument("--out", default="evidence/screenshots")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    start = f"-PT{int(a.hours * 60)}M"

    body = json.loads(aws("cloudwatch", "get-dashboard", "--dashboard-name",
                          f"{PREFIX}-platform")["DashboardBody"])
    for w in body["widgets"]:
        if w.get("type") != "metric":
            continue
        p = dict(w["properties"])
        p.pop("region", None)
        p.update(start=start, end="P0D", width=900, height=400)
        render(p, os.path.join(a.out, f"cw-{slug(p.get('title', 'widget'))}.png"))

    alarms = aws("cloudwatch", "describe-alarms", "--alarm-name-prefix", PREFIX)
    for al in alarms.get("MetricAlarms", []):
        w = {"title": f"{al['AlarmName']} ({al['StateValue']})",
             "annotations": {"alarms": [al["AlarmArn"]]},
             "start": start, "end": "P0D", "width": 900, "height": 300}
        render(w, os.path.join(a.out, f"cw-alarm-{slug(al['AlarmName'].removeprefix(PREFIX))}.png"))


if __name__ == "__main__":
    sys.exit(main())
