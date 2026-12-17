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
    # fixed executable and arguments built in this file, no shell
    out = subprocess.run(  # noqa: S603
        ["aws", *args, "--output", "json"],  # noqa: S607
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    return json.loads(out) if out.strip() else {}


def render(widget, path):
    try:
        data = aws("cloudwatch", "get-metric-widget-image", "--metric-widget", json.dumps(widget))
    except subprocess.CalledProcessError as e:
        print("skipped", path, "-", (e.stderr or "").strip().splitlines()[-1:])
        return
    with open(path, "wb") as f:
        f.write(base64.b64decode(data["MetricWidgetImage"]))
    print("wrote", path)


def slug(text):
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")[:60]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--hours", type=float, default=3)
    ap.add_argument("--start", help="absolute ISO start, e.g. 2026-12-15T14:00:00Z (overrides --hours)")
    ap.add_argument("--end", default="P0D", help="absolute ISO end (with --start)")
    ap.add_argument("--out", default="evidence/screenshots")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    start = a.start or f"-PT{int(a.hours * 60)}M"
    end = a.end if a.start else "P0D"

    body = json.loads(aws("cloudwatch", "get-dashboard", "--dashboard-name", f"{PREFIX}-platform")["DashboardBody"])
    for w in body["widgets"]:
        if w.get("type") != "metric":
            continue
        p = dict(w["properties"])
        p.pop("region", None)
        title = p.get("title", "widget")
        # the prefix in the picture itself, so every screenshot is labelled (report template rule)
        p.update(start=start, end=end, width=900, height=400, title=f"{PREFIX} · {title}")
        render(p, os.path.join(a.out, f"cw-{slug(title)}.png"))

    alarms = aws("cloudwatch", "describe-alarms", "--alarm-name-prefix", PREFIX)
    for al in alarms.get("MetricAlarms", []):
        # The image API ignores alarm annotations, so draw the alarm's own metric
        # (or metric-math expression) with its threshold as a horizontal line.
        if "MetricName" in al:
            dims = [x for d in al.get("Dimensions", []) for x in (d["Name"], d["Value"])]
            stat = al.get("ExtendedStatistic") or al.get("Statistic")
            metrics = [[al["Namespace"], al["MetricName"], *dims, {"stat": stat, "period": al["Period"]}]]
        else:
            metrics = []
            for q in al["Metrics"]:
                opts = {"id": q["Id"], "visible": q.get("ReturnData", True)}
                if "Expression" in q:
                    metrics.append([{"expression": q["Expression"], "label": q.get("Label", q["Id"]), **opts}])
                else:
                    m = q["MetricStat"]["Metric"]
                    dims = [x for d in m.get("Dimensions", []) for x in (d["Name"], d["Value"])]
                    metrics.append(
                        [
                            m["Namespace"],
                            m["MetricName"],
                            *dims,
                            {"stat": q["MetricStat"]["Stat"], "period": q["MetricStat"]["Period"], **opts},
                        ]
                    )
        w = {
            "title": f"{al['AlarmName']}  [{al['StateValue']}]  {al['ComparisonOperator']} {al['Threshold']:g}",
            "metrics": metrics,
            "view": "timeSeries",
            "annotations": {"horizontal": [{"value": al["Threshold"], "label": "alarm threshold", "color": "#d62728"}]},
            "start": start,
            "end": end,
            "width": 900,
            "height": 300,
        }
        render(w, os.path.join(a.out, f"cw-alarm-{slug(al['AlarmName'].removeprefix(PREFIX))}.png"))


if __name__ == "__main__":
    sys.exit(main())
