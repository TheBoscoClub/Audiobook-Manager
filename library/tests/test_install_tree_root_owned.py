"""The system install tree and its venv are root-owned (bd Audiobook-Manager-mnbr).

Root executes /opt/audiobooks: the upgrade helper runs its scripts and pip in
its venv, and the operator runs its commands with sudo. While the tree belonged
to the service account, anyone running as that account could plant code root
would run. Install and upgrade now set the tree to root:root (world-readable;
services only read it), the app venv's pip runs as root, and the audible venv —
which only the service account runs — is never pip-installed as root.

These are text checks on the scripts: setting ownership needs root, so the
behaviour itself is proven on the test VM (see the bd issue).
"""

from __future__ import annotations

import re
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

ROOT = Path(__file__).resolve().parents[2]
UPGRADE = (ROOT / "upgrade.sh").read_text()
INSTALL = (ROOT / "install.sh").read_text()
MANIFEST = (ROOT / "scripts" / "install-manifest.sh").read_text()


def _fn(text: str, name: str) -> str:
    start = text.index(f"{name}() {{")
    return text[start : text.index("\n}\n", start)]


def test_nothing_chowns_the_install_tree_or_app_venv_to_the_service_account():
    tree = re.compile(
        r'chown -R [^\n]*audiobooks:audiobooks[^\n]*"\$(target|target_dir|APP_DIR|venv)"'
    )
    assert not tree.findall(UPGRADE)
    assert not re.search(
        r'chown -R [^\n]*audiobooks:audiobooks[^\n]*"\$\{?APP_DIR\}?(/library/venv)?"', INSTALL
    )
    assert not re.search(
        r"chown -R \"\$\{SERVICE_USER\}:\$\{SERVICE_GROUP\}\" \"\$APP_DIR\"", INSTALL
    )


def test_install_and_upgrade_set_the_tree_root_owned():
    assert 'sudo chown -R root:root "$target_dir"' in _fn(
        UPGRADE, "verify_installation_permissions"
    )
    assert 'sudo chown -R root:root "$target"' in UPGRADE
    assert 'sudo chown -R root:root "${APP_DIR}"' in INSTALL
    assert 'sudo chown -R "${TREE_OWNER}:${TREE_GROUP}" "$APP_DIR"' in INSTALL


def test_the_ownership_check_expects_root():
    body = _fn(UPGRADE, "verify_installation_permissions")
    assert "! -user root -o ! -group root" in body
    assert "! -user audiobooks" not in body


def test_app_venv_pip_runs_as_its_root_owner():
    for name in ("sync_python_dependencies", "_record_installed_requirements"):
        assert "UPGRADE_VENV_OWNER:-root" in _fn(UPGRADE, name), name
    assert 'sudo -u audiobooks "${APP_DIR}/library/venv/bin/pip"' not in INSTALL


def test_audible_venv_pip_never_runs_as_root():
    i = UPGRADE.index("# Sync audible-cli isolated venv")
    block = UPGRADE[i : UPGRADE.index("audible-cli venv not found", i)]
    assert "_aud_runner=(runuser -u audiobooks --)" in block
    assert re.search(r"if \[\[ \$EUID -eq 0 \]\]; then\s+_aud_runner=\(runuser", block)


def test_manifest_lists_the_install_root_as_root_owned():
    assert '"${LIB_DIR}|root:root|0755"' in MANIFEST
    assert '"${LIB_DIR}|audiobooks:audiobooks' not in MANIFEST


def test_a_tls_key_inside_the_tree_stays_readable_to_the_proxy():
    # the default certs dir is library/certs inside the tree; the proxy runs as
    # the service account, so after the root chown the key is root:audiobooks 0640
    body = _fn(UPGRADE, "verify_installation_permissions")
    # applied after the normalising chown and after the check's re-chown, and
    # the check does not count the key as wrong (it would re-chown it away)
    assert body.count("_tree_key_readable_by_proxy ") == 2
    assert '-path "$target_dir/library/certs/server.key" -user root -group audiobooks' in body
    fn = _fn(UPGRADE, "_tree_key_readable_by_proxy")
    assert '"$target/library/certs/server.key"' in fn
    assert 'sudo chgrp audiobooks "$key" && sudo chmod 640 "$key"' in fn
    assert 'sudo chgrp audiobooks "$_tree_key" && sudo chmod 640 "$_tree_key"' in INSTALL
    assert 'sudo chown root:audiobooks "${CERT_DIR}/server.key"' in INSTALL
