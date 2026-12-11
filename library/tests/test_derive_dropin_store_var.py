"""
The API's derive-secrets drop-in carries no host's credential-store name.

bd Audiobook-Manager-1c32: systemd/audiobook-api-derive-secrets.conf.example
named one installation's store variable and that installation's tooling
project. The store variable is now an installation value —
CLOUDFLARE_PURGE_TOKEN_STORE_VAR, from the environment or audiobooks.conf —
and upgrade.sh renders the template with it. Unset means no drop-in is
written; one already installed is left as it is, so an existing host keeps
working until its conf carries the key.

The tests EXECUTE upgrade.sh's _install_api_derive_dropin against a temp
template, config and destination; nothing touches /etc or sudo.
"""

import re
import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

PROJECT_ROOT = Path(__file__).parent.parent.parent
UPGRADE_SH = PROJECT_ROOT / "upgrade.sh"
TEMPLATE = PROJECT_ROOT / "systemd" / "audiobook-api-derive-secrets.conf.example"
STORE_NAME = "EXAMPLE_STORE_ENTRY_7"  # a made-up name, nobody's real entry


def _extract(name: str, text: str) -> str:
    match = re.search(rf"^{name}\(\) \{{\n.*?^\}}\n", text, re.MULTILINE | re.DOTALL)
    assert match, f"{name}() not found in upgrade.sh"
    return match.group(0)


def _install(
    tmp_path: Path, env: dict | None = None, conf_text: str | None = None, dry_run="false"
):
    text = UPGRADE_SH.read_text()
    funcs = "\n".join(
        _extract(n, text)
        for n in ("_purge_privileged", "_conf_key_value", "_install_api_derive_dropin")
    )
    conf = tmp_path / "audiobooks.conf"
    if conf_text is not None:
        conf.write_text(conf_text)
    dest_dir = tmp_path / "dropin.d"
    script = (
        "set -e\n"
        "RED='' GREEN='' YELLOW='' BLUE='' NC=''\n"
        f"DRY_RUN={dry_run}\n"
        f"{funcs}\n"
        f'_install_api_derive_dropin "{TEMPLATE}" "{dest_dir}" ""\n'
        'echo "rc=$?"\n'
    )
    run_env = {"PATH": "/usr/bin:/bin", "AUDIOBOOKS_CONF": str(conf)}
    run_env.update(env or {})
    proc = subprocess.run(
        ["bash", "-c", script], env=run_env, capture_output=True, text=True, timeout=30, check=False
    )
    return proc, dest_dir / "derive-secrets.conf"


def test_template_names_no_host_value():
    text = TEMPLATE.read_text()
    assert "@CLOUDFLARE_PURGE_TOKEN_STORE_VAR@" in text
    assert "cloudflare-manager" not in text
    assert "CF_TOKEN_CACHE_PURGE" not in text


def test_store_var_from_the_environment_is_rendered(tmp_path):
    proc, dest = _install(tmp_path, {"CLOUDFLARE_PURGE_TOKEN_STORE_VAR": STORE_NAME})
    assert "rc=0" in proc.stdout, proc.stdout + proc.stderr
    text = dest.read_text()
    assert (
        f"ExecStartPre=+/usr/bin/derive-service-secret {STORE_NAME} "
        "/run/audiobooks/cloudflare-purge-token audiobooks"
    ) in text
    assert "@CLOUDFLARE_PURGE_TOKEN_STORE_VAR@" not in text
    assert (dest.stat().st_mode & 0o777) == 0o644


def test_store_var_from_the_config_is_rendered(tmp_path):
    proc, dest = _install(tmp_path, conf_text=f'CLOUDFLARE_PURGE_TOKEN_STORE_VAR="{STORE_NAME}"\n')
    assert "rc=0" in proc.stdout, proc.stdout + proc.stderr
    assert f"derive-service-secret {STORE_NAME} /run/audiobooks/" in dest.read_text()


def test_unset_store_var_writes_nothing_and_says_which_key(tmp_path):
    proc, dest = _install(tmp_path, conf_text='CF_ZONE_ID="abc"\n')
    assert "rc=0" in proc.stdout, proc.stdout + proc.stderr
    assert not dest.exists()
    assert "CLOUDFLARE_PURGE_TOKEN_STORE_VAR" in proc.stdout, proc.stdout


def test_unset_store_var_leaves_an_installed_dropin_alone(tmp_path):
    dest_dir = tmp_path / "dropin.d"
    dest_dir.mkdir()
    (dest_dir / "derive-secrets.conf").write_text("# installed earlier\n")
    proc, dest = _install(tmp_path)
    assert "rc=0" in proc.stdout, proc.stdout + proc.stderr
    assert dest.read_text() == "# installed earlier\n"
    assert "left unchanged" in proc.stdout, proc.stdout


@pytest.mark.parametrize("bad", ["a b", "x;rm", "1ABC", "a/b", "a|b"])
def test_malformed_store_var_is_refused(tmp_path, bad):
    proc, dest = _install(tmp_path, {"CLOUDFLARE_PURGE_TOKEN_STORE_VAR": bad})
    assert "rc=0" in proc.stdout, proc.stdout + proc.stderr
    assert not dest.exists()
    assert "not a valid" in proc.stdout, proc.stdout


def test_dry_run_writes_nothing(tmp_path):
    proc, dest = _install(
        tmp_path, {"CLOUDFLARE_PURGE_TOKEN_STORE_VAR": STORE_NAME}, dry_run="true"
    )
    assert "rc=0" in proc.stdout, proc.stdout + proc.stderr
    assert not dest.exists()
    assert "Would install" in proc.stdout, proc.stdout
