import pytest
from fastapi.testclient import TestClient

from app.config import ConfigError, load_settings
from app.main import create_app
from app.security import check_password

GOOD_KEY = "x" * 40


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRET_KEY", GOOD_KEY)
    monkeypatch.setenv("DB_URL", "sqlite://")
    monkeypatch.setenv("STORAGE_BACKEND", "local")
    monkeypatch.setenv("BUCKET", str(tmp_path / "uploads"))
    monkeypatch.setenv("APP_OWNER", "Test Student 123")
    with TestClient(create_app()) as c:
        yield c


def test_health_and_ready(client):
    assert client.get("/healthz").json() == {"status": "ok"}
    r = client.get("/readyz")
    assert r.status_code == 200
    assert r.json()["checks"] == {"db": True, "storage": True}


def test_home_and_info_show_owner(client):
    assert "Test Student 123" in client.get("/").text
    info = client.get("/info").json()
    assert info["owner"] == "Test Student 123"
    assert info["db_engine"] == "sqlite"


def test_items_crud(client):
    r = client.post("/api/items", json={"title": "Lab 1", "description": "docker"})
    assert r.status_code == 201
    item_id = r.json()["id"]
    assert client.get(f"/api/items/{item_id}").json()["title"] == "Lab 1"
    r = client.put(f"/api/items/{item_id}", json={"title": "Lab 1 v2"})
    assert r.json()["title"] == "Lab 1 v2"
    assert len(client.get("/api/items").json()) == 1
    assert client.delete(f"/api/items/{item_id}").status_code == 204
    assert client.get(f"/api/items/{item_id}").status_code == 404


def test_attachment_roundtrip(client):
    item_id = client.post("/api/items", json={"title": "with file"}).json()["id"]
    r = client.post(f"/api/items/{item_id}/attachment", files={"file": ("a.png", b"hello", "image/png")})
    assert r.json()["attachment_name"] == "a.png"
    assert client.get(f"/api/items/{item_id}/attachment").content == b"hello"


def test_metrics(client):
    client.post("/api/items", json={"title": "m"})
    body = client.get("/metrics").text
    assert "http_requests_total" in body
    assert "items_total 1.0" in body
    assert "db_up 1.0" in body


def test_password_checker(client):
    weak = client.post("/api/admin/check-password", json={"password": "password"}).json()
    assert weak["ok"] is False
    assert weak["rules"]["not_common"] is False
    assert check_password("Str0ng!Passw0rd#2026")["ok"] is True
    assert check_password("Short1!", min_length=12)["rules"]["min_length"] is False


def test_non_image_rejected(client):
    item_id = client.post("/api/items", json={"title": "not a photo"}).json()["id"]
    r = client.post(f"/api/items/{item_id}/attachment", files={"file": ("a.txt", b"x", "text/plain")})
    assert r.status_code == 415


def test_alb_trace_id_used_as_request_id(client):
    r = client.get("/healthz", headers={"x-amzn-trace-id": "Root=1-abc-def"})
    assert r.headers["x-request-id"] == "Root=1-abc-def"


def _policy(client, candidate):
    """POST a candidate to the app's password checker (test values, not credentials)."""
    return client.post("/api/admin/check-password", json={"password": candidate}).json()


def test_variant_password_policy(client):
    """Variant ci-dias-abris-5261: min length 15, symbol required (default settings)."""
    r = _policy(client, "Abcdefgh" + "1234567")
    assert r["min_length"] == 15 and r["require_symbol"] is True
    assert r["ok"] is False and r["rules"]["has_symbol"] is False  # 15 chars but no symbol
    assert _policy(client, "Sh0rt!" + "Pass")["ok"] is False
    assert _policy(client, "Gallery#" + "Photo2026")["ok"] is True


def test_secret_key_required(monkeypatch):
    monkeypatch.setenv("DB_URL", "sqlite://")
    monkeypatch.setenv("SECRET_KEY", "too-short")
    with pytest.raises(ConfigError):
        load_settings()


def test_secrets_from_files(tmp_path, monkeypatch):
    (tmp_path / "key").write_text(GOOD_KEY + "\n")
    (tmp_path / "pw").write_text("p@ss/word")
    monkeypatch.delenv("SECRET_KEY", raising=False)
    monkeypatch.setenv("SECRET_KEY_FILE", str(tmp_path / "key"))
    monkeypatch.setenv("DB_PASSWORD_FILE", str(tmp_path / "pw"))
    monkeypatch.setenv("DB_URL", "postgresql+psycopg://app_rw:${DB_PASSWORD}@db:5432/campus")
    s = load_settings()
    assert s.secret_key == GOOD_KEY
    assert s.db_url == "postgresql+psycopg://app_rw:p%40ss%2Fword@db:5432/campus"
    assert s.db_engine == "postgresql"


def test_clickhouse_dsn_password_is_percent_decoded():
    from app.analytics import parse_dsn

    sample = "p@ss#" + "word/1"  # test value, not a credential
    from urllib.parse import quote

    args = parse_dsn("clickhouse://analytics:" + quote(sample, safe="") + "@ch.local:8123/gallery")
    assert args == {
        "host": "ch.local",
        "port": 8123,
        "username": "analytics",
        "password": sample,
        "database": "gallery",
    }


def test_clickhouse_client_has_no_session(monkeypatch):
    """The shared client must not use a ClickHouse session (sessions reject concurrent queries)."""
    import sys
    import types

    from app.analytics import Analytics

    seen = {}

    class FakeClient:
        def command(self, sql):
            return None

    def get_client(**kwargs):
        seen.update(kwargs)
        return FakeClient()

    monkeypatch.setitem(sys.modules, "clickhouse_connect", types.SimpleNamespace(get_client=get_client))
    a = Analytics("clickhouse://analytics:x@ch.local:8123/gallery", owner="test")
    assert a.enabled
    assert seen["autogenerate_session_id"] is False
