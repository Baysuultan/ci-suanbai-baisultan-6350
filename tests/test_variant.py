"""Tests for the personal variant: password policy (14 chars, no symbol) and presigned download links."""

import re
import secrets
import string
from pathlib import Path

import boto3
import pytest
from moto import mock_aws

from app.security import check_password
from app.storage import S3Storage

ROOT = Path(__file__).resolve().parents[1]
TFVARS = ROOT / "terraform" / "terraform.tfvars"


def tfvar(name: str) -> str:
    match = re.search(rf"^\s*{name}\s*=\s*\"?([^\"\n#]+)\"?", TFVARS.read_text(), re.MULTILINE)
    assert match, f"{name} missing in {TFVARS}"
    return match.group(1).strip()


VARIANT_MIN = int(tfvar("password_min_length"))
VARIANT_SYMBOL = tfvar("password_require_symbol") == "true"


def test_variant_values_in_tfvars():
    assert VARIANT_MIN == 14
    assert VARIANT_SYMBOL is False


def test_policy_accepts_long_password_without_symbol():
    result = check_password("CampusMapsPoi2026x", VARIANT_MIN, VARIANT_SYMBOL)
    assert result["ok"] is True
    assert result["rules"]["has_symbol"] is False  # reported, but not required


@pytest.mark.parametrize(
    ("password", "failed_rule"),
    [
        ("Short1Abc", "min_length"),  # 9 < 14
        ("CampusMaps2026", None),  # exactly 14: passes
        ("campusmapspoi2026", "has_upper"),
        ("CAMPUSMAPSPOI2026", "has_lower"),
        ("CampusMapsPoiXyz", "has_digit"),
    ],
)
def test_policy_rules(password, failed_rule):
    result = check_password(password, VARIANT_MIN, VARIANT_SYMBOL)
    if failed_rule is None:
        assert result["ok"] is True
    else:
        assert result["ok"] is False
        assert result["rules"][failed_rule] is False


def test_symbol_rule_only_when_required():
    assert check_password("CampusMapsPoi2026x", 14, require_symbol=True)["ok"] is False
    assert check_password("CampusMapsPoi2026x!", 14, require_symbol=True)["ok"] is True


def test_generated_passwords_satisfy_policy():
    """Same recipe as random_password in terraform/modules/secrets: length 24, letters + digits, no symbols."""
    alphabet = string.ascii_letters + string.digits
    for _ in range(200):
        while True:
            pw = "".join(secrets.choice(alphabet) for _ in range(24))
            if any(c.isupper() for c in pw) and any(c.islower() for c in pw) and any(c.isdigit() for c in pw):
                break
        assert check_password(pw, VARIANT_MIN, VARIANT_SYMBOL)["ok"], pw


def test_terraform_generator_matches_policy():
    """random_password in terraform/modules/secrets must produce policy-compliant passwords."""
    root = (ROOT / "terraform" / "main.tf").read_text()
    length = int(re.search(r"password_length\s*=\s*(\d+)", root).group(1))
    assert length >= VARIANT_MIN
    hcl = (ROOT / "terraform" / "modules" / "secrets" / "main.tf").read_text()
    blocks = re.findall(r'resource "random_password" "(\w+)" \{(.*?)\n\}', hcl, re.DOTALL)
    assert blocks
    for name, body in blocks:
        assert re.search(r"special\s*=\s*false", body), f"{name}: symbols are not required by the variant"
        if name != "k3s_token":  # the join token is not a password checked by the policy
            for rule in ("min_upper", "min_lower", "min_numeric"):
                assert re.search(rf"{rule}\s*=\s*[1-9]", body), f"{name}: {rule}"


def test_api_uses_variant_policy(client):
    r = client.post("/api/admin/check-password", json={"password": "CampusMapsPoi2026x"}).json()
    assert r["ok"] is True
    assert r["min_length"] == 14
    assert r["require_symbol"] is False
    assert client.post("/api/admin/check-password", json={"password": "Short1Abc"}).json()["ok"] is False


def _with_attachment(client) -> int:
    item_id = client.post("/api/items", json={"title": "Main library entrance"}).json()["id"]
    client.post(f"/api/items/{item_id}/attachment", files={"file": ("map.txt", b"poi", "text/plain")})
    return item_id


def test_local_signed_url_roundtrip(client):
    item_id = _with_attachment(client)
    body = client.get(f"/api/items/{item_id}/attachment/url").json()
    assert body["expires_in"] == 300
    r = client.get(body["url"])
    assert r.status_code == 200
    assert r.content == b"poi"


def test_local_signed_url_expires(client, monkeypatch):
    import app.main as main

    item_id = _with_attachment(client)
    url = client.get(f"/api/items/{item_id}/attachment/url?ttl=5").json()["url"]
    real_time = main.time.time
    monkeypatch.setattr(main.time, "time", lambda: real_time() + 10)
    r = client.get(url)
    assert r.status_code == 403
    assert r.json()["detail"] == "link expired"


def test_local_signed_url_rejects_tampering(client):
    item_id = _with_attachment(client)
    url = client.get(f"/api/items/{item_id}/attachment/url").json()["url"]
    assert client.get(url[:-4] + "0000").status_code == 403


def test_url_without_attachment_is_404(client):
    item_id = client.post("/api/items", json={"title": "no file"}).json()["id"]
    assert client.get(f"/api/items/{item_id}/attachment/url").status_code == 404


@mock_aws
def test_s3_presigned_url(monkeypatch):
    monkeypatch.setenv("AWS_DEFAULT_REGION", "us-east-1")
    boto3.client("s3", region_name="us-east-1").create_bucket(Bucket="ci-suanbai-baisultan-6350-files")
    s3 = S3Storage("ci-suanbai-baisultan-6350-files")
    s3.put("items/1/abc", b"poi", "text/plain")
    url = s3.presigned_url("items/1/abc", "map.txt", "text/plain", 300)
    assert "X-Amz-Expires=300" in url
    assert "X-Amz-Signature=" in url
    assert "response-content-disposition" in url


def test_k8s_and_terraform_apply_variant():
    hpa = (ROOT / "k8s" / "app" / "hpa.yaml").read_text()
    assert f"averageUtilization: {tfvar('hpa_cpu_target')}" in hpa
    assert "minReplicas: 2" in hpa
    cm = (ROOT / "k8s" / "app" / "configmap.yaml").read_text()
    assert 'APP_NAME: "Campus maps POIs"' in cm
    assert f'PASSWORD_MIN_LENGTH: "{VARIANT_MIN}"' in cm
    assert 'PASSWORD_REQUIRE_SYMBOL: "false"' in cm
    assert tfvar("vpc_cidr") == "10.93.0.0/16"
    assert tfvar("name_prefix") == "ci-suanbai-baisultan-6350"
    assert tfvar("alert_cpu_pct") == "70"
    assert tfvar("alert_5xx_per_min") == "20"
    assert tfvar("backup_retention_days") == "30"
