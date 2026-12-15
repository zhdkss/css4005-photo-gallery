"""Variant consistency checks (run in CI): the personal variant in
terraform/envs/prod/terraform.tfvars must be the value actually used by the
Kubernetes manifests, the app checker and the password generator."""

import re
import secrets
import string
from pathlib import Path

import yaml

from app.security import check_password

ROOT = Path(__file__).resolve().parents[1]


def tfvars() -> dict:
    out = {}
    for line in (ROOT / "terraform/envs/prod/terraform.tfvars").read_text().splitlines():
        m = re.match(r'^\s*(\w+)\s*=\s*("[^"]*"|\S+)', line)
        if m:
            v = m.group(2).strip('"')
            out[m.group(1)] = {"true": True, "false": False}.get(v, int(v) if v.isdigit() else v)
    return out


V = tfvars()


def k8s(name: str) -> dict:
    return yaml.safe_load((ROOT / "k8s/app" / name).read_text())


def test_variant_values():
    assert V["prefix"] == "ci-dias-abris-5261"
    assert V["vpc_cidr"] == "10.80.0.0/16"
    assert V["traffic_pattern"] == "spiky"
    assert (V["rpo_minutes"], V["rto_minutes"], V["monthly_budget_usd"]) == (60, 240, 25)
    assert V["db_engine"] == "mysql" and V["clickhouse_required"] is True
    assert V["cluster"] == "managed-k8s-if-credits" and V["cluster_build"] == "k3s-on-autoscaled-vms"
    assert (V["alert_cpu_pct"], V["alert_5xx_per_min"], V["backup_retention_days"]) == (80, 5, 7)
    assert V["node_cpu_target"] < V["alert_cpu_pct"]


def test_hpa_uses_variant_target():
    hpa = k8s("hpa.yaml")
    target = hpa["spec"]["metrics"][0]["resource"]["target"]["averageUtilization"]
    assert target == V["hpa_cpu_target"] == 60
    assert hpa["spec"]["minReplicas"] >= 2


def test_configmap_uses_variant_password_policy_and_prefix():
    data = k8s("configmap.yaml")["data"]
    assert int(data["PASSWORD_MIN_LENGTH"]) == V["password_min_length"] == 15
    assert (data["PASSWORD_REQUIRE_SYMBOL"] == "true") is V["password_require_symbol"]
    assert data["BUCKET"].startswith(f"{V['prefix']}-photos")
    assert data["DB_URL"].startswith("mysql+pymysql://app_rw:")


def test_deployment_is_production_shaped():
    d = k8s("deployment.yaml")["spec"]
    pod = d["template"]["spec"]
    c = pod["containers"][0]
    assert d["replicas"] >= 2
    assert c["livenessProbe"]["httpGet"]["path"] == "/healthz"
    assert c["readinessProbe"]["httpGet"]["path"] == "/readyz"
    assert c["resources"]["requests"] and c["resources"]["limits"]
    assert pod["securityContext"]["runAsNonRoot"] is True
    assert any(t["topologyKey"] == "topology.kubernetes.io/zone" for t in pod["topologySpreadConstraints"])


def _generated_password(length: int, symbols: str) -> str:
    """Same rules as terraform/modules/passwords (random_password)."""
    alphabet = string.ascii_letters + string.digits + symbols
    while True:
        p = "".join(secrets.choice(alphabet) for _ in range(length))
        if (
            sum(c.isupper() for c in p) >= 2
            and sum(c.islower() for c in p) >= 2
            and sum(c.isdigit() for c in p) >= 2
            and sum(c in symbols for c in p) >= 2
        ):
            return p


def test_generated_passwords_satisfy_variant_policy():
    tf = (ROOT / "terraform/modules/passwords/main.tf").read_text()
    symbols = re.search(r'symbols\s*=\s*"([^"]+)"', tf).group(1)
    length = max(24, V["password_min_length"])
    assert "max(24, var.min_length)" in tf
    for _ in range(500):
        p = _generated_password(length, symbols)
        assert check_password(p, V["password_min_length"], V["password_require_symbol"])["ok"], p


def test_weak_passwords_rejected_by_variant_policy():
    for weak in ["password", "Short1!", "NoSymbolsHere12345", "alllowercase#12345", "ALLUPPER#1234567"]:
        assert not check_password(weak, V["password_min_length"], V["password_require_symbol"])["ok"], weak


def test_db_password_policy_in_startup_script():
    sh = (ROOT / "scripts/userdata/mysql.sh.tftpl").read_text()
    assert "validate_password.length = ${password_min_length}" in sh
    assert "special_char_count = ${require_symbol ? 1 : 0}" in sh
    db = (ROOT / "terraform/envs/prod/main.tf").read_text()
    assert "password_min_length     = var.password_min_length" in db
