"""Audiobook-Manager-b49: the installed uninstall.sh tracks the release; dev/ is never installed.

Before this, upgrade.sh copied neither uninstall.sh nor dev/, so an install root kept the
uninstall.sh and dev/*.sh of its first install for ever (one kept six unsafe deletions the
repo had fixed). Now:

* install.sh plants <install root>/uninstall.sh (system and user) and upgrade.sh refreshes it
  on every upgrade (``install_uninstaller``, called from ``do_upgrade``);
* dev/ (dev server scripts, dev Caddyfile, dev-mode auth key) is project tooling: install.sh
  never copies it, and the reconciler removes a stale copy as an OBSOLETE_ROOT_PATHS entry,
  which upgrade.sh runs only after its full-tree backup;
* uninstall.sh removes the whole install root (dev/ with it), every bin link into it, the
  Caddy site config and this app's Caddy pages, with guarded deletions only.

Everything runs against tmp dirs. install.sh and do_upgrade are executed as slices of the real
script text (their privileged tails never run); uninstall.sh runs end-to-end in --user mode
under a fake $HOME with its /tmp sweep pointed at a tmp dir, or is sourced for its functions.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import stat
import subprocess
from pathlib import Path

import pytest

from tests.test_uninstall_keep_data import (
    UNINSTALL,
    _no_user_bus,
    _run_uninstall,
    runtime_root,
    stubbed_path,
    systemctl_stub,
)
from tests.test_upgrade_deps_and_purge import _fixture, _reconcile

# As root the uninstaller puts /usr/bin ahead of the systemctl stub: the real
# system manager would answer. Never run these as root.
pytestmark = [
    pytest.mark.requires_repo_source,
    pytest.mark.skipif(os.geteuid() == 0, reason="uninstall tests never run as root"),
]

ROOT = Path(__file__).resolve().parents[2]
UPGRADE_SH = ROOT / "upgrade.sh"
INSTALL_SH = ROOT / "install.sh"
MANIFEST_JSON = ROOT / "install-manifest.json"

STALE = '#!/bin/bash\n# stale first-install copy\nrm -rf "$target"\n'


def _bash(script: str, env_extra: dict[str, str] | None = None, cwd: Path | None = None):
    env = os.environ.copy()
    env.update(env_extra or {})
    return subprocess.run(
        ["bash", "-c", script],
        capture_output=True,
        text=True,
        env=env,
        cwd=cwd,
        check=False,
        timeout=60,
    )


def _mode(p: Path) -> int:
    return stat.S_IMODE(p.stat().st_mode)


def _seed_dev(root: Path) -> None:
    (root / "dev").mkdir(parents=True)
    (root / "dev" / "start-dev.sh").write_text("#!/bin/bash\necho dev\n")
    (root / "dev" / "Caddyfile").write_text(":9090 {}\n")
    key = root / "dev" / "auth-dev.key"
    key.write_text("fake-dev-key-not-a-secret\n")
    key.chmod(0o600)


# --------------------------------------------------------------------------
# upgrade.sh: uninstall.sh is refreshed on every upgrade
# --------------------------------------------------------------------------
def _upgrade_prelude() -> str:
    return (
        f'UPGRADE_SH_SOURCE_ONLY=1 source "{UPGRADE_SH}"\nRED="" GREEN="" BLUE="" YELLOW="" NC=""\n'
    )


def test_install_uninstaller_replaces_stale_copy_byte_for_byte(tmp_path):
    target = tmp_path / "install"
    target.mkdir()
    stale = target / "uninstall.sh"
    stale.write_text(STALE)
    stale.chmod(0o644)
    proc = _bash(
        _upgrade_prelude()
        + f'DRY_RUN=false\ninstall_uninstaller "{ROOT}" "{target}" ""\necho "RC=$?"\n'
    )
    assert "RC=0" in proc.stdout, proc.stdout + proc.stderr
    assert stale.read_bytes() == (ROOT / "uninstall.sh").read_bytes()
    assert _mode(stale) == 0o755
    assert "Updated: uninstall.sh" in proc.stdout


def test_install_uninstaller_dry_run_changes_nothing(tmp_path):
    target = tmp_path / "install"
    target.mkdir()
    (target / "uninstall.sh").write_text(STALE)
    proc = _bash(_upgrade_prelude() + f'DRY_RUN=true\ninstall_uninstaller "{ROOT}" "{target}" ""\n')
    assert (target / "uninstall.sh").read_text() == STALE
    assert "[DRY-RUN] Would update: uninstall.sh" in proc.stdout, proc.stdout + proc.stderr


def test_install_uninstaller_missing_source_fails_loudly(tmp_path):
    target = tmp_path / "install"
    target.mkdir()
    (target / "uninstall.sh").write_text(STALE)
    proc = _bash(
        _upgrade_prelude()
        + f'DRY_RUN=false\ninstall_uninstaller "{tmp_path}/none" "{target}" "" || echo "RC=$?"\n'
    )
    assert "RC=1" in proc.stdout
    assert "not refreshed" in proc.stdout
    assert (target / "uninstall.sh").read_text() == STALE


def _do_upgrade_head() -> str:
    """do_upgrade from its start up to the lib sync: the scripts/ copy, the root management
    scripts and the uninstaller refresh. Everything after (systemd, /etc, caddy) never runs."""
    text = UPGRADE_SH.read_text()
    start = text.index("do_upgrade() {")
    end = text.index("    # Upgrade lib\n", start)
    return "do_upgrade_head() {" + text[start + len("do_upgrade() {") : end] + "    set -e\n}\n"


def test_do_upgrade_refreshes_stale_uninstaller_in_target(tmp_path):
    target = tmp_path / "install"
    (target / "scripts").mkdir(parents=True)
    (target / "uninstall.sh").write_text(STALE)
    script = (
        _upgrade_prelude()
        + "DRY_RUN=false\n"
        + "prepare_python_environment() { return 0; }\n"
        + _do_upgrade_head()
        + f'do_upgrade_head "{ROOT}" "{target}"\necho "RC=$?"\n'
    )
    proc = _bash(script)
    assert "RC=0" in proc.stdout, proc.stdout + proc.stderr
    assert (target / "uninstall.sh").read_bytes() == (ROOT / "uninstall.sh").read_bytes()
    assert _mode(target / "uninstall.sh") == 0o755
    # the same prefix still refreshes the root management scripts under scripts/
    assert (target / "scripts" / "upgrade.sh").read_bytes() == UPGRADE_SH.read_bytes()


def _do_upgrade_spliced() -> str:
    """The real do_upgrade with its privileged middle cut out: its head (scripts/, root
    management scripts, the uninstaller refresh and the lib step after it) joined to its
    real result block. The library/converter/systemd//etc/caddy/service steps never run."""
    text = UPGRADE_SH.read_text()
    start = text.index("do_upgrade() {")
    mid = text.index("    # Upgrade library (web app, backend, etc.)\n", start)
    tail = text.index("    # Result. Return BEFORE set -e", mid)
    end = text.index("\n}\n", tail)
    return text[start:mid] + text[tail:end] + "\n}\n"


def _main_caller_block() -> str:
    """The top-level code that runs do_upgrade for a project-tree upgrade and judges it."""
    text = UPGRADE_SH.read_text()
    start = text.rindex('do_upgrade "$PROJECT_DIR" "$TARGET_DIR"')
    end = text.index("\nfi\n", start) + len("\nfi\n")
    return text[start:end]


def _run_spliced_upgrade(tmp_path: Path, with_uninstaller: bool):
    project = tmp_path / "release"
    (project / "scripts").mkdir(parents=True)
    (project / "lib").mkdir()
    (project / "lib" / "audiobook-config.sh").write_text("# new cfg\n")
    (project / "VERSION").write_text("9.9.9\n")
    if with_uninstaller:
        shutil.copy2(UNINSTALL, project / "uninstall.sh")
    target = tmp_path / "install"
    (target / "scripts").mkdir(parents=True)
    (target / "lib").mkdir()
    (target / "lib" / "audiobook-config.sh").write_text("# old cfg\n")
    (target / "uninstall.sh").write_text(STALE)
    script = (
        "set -e\n"  # as the real script runs: do_upgrade must not trip errexit in its caller
        + _upgrade_prelude()
        + "DRY_RUN=false\nSKIP_SERVICE_LIFECYCLE=true\n"
        + "prepare_python_environment() { return 0; }\n"
        + _do_upgrade_spliced()
        + f'PROJECT_DIR="{project}"\nTARGET_DIR="{target}"\n'
        + _main_caller_block()
        + 'echo "CALLER-REPORTED-SUCCESS"\n'
    )
    return _bash(script), target


def test_upgrade_from_tree_without_uninstaller_reports_failure(tmp_path):
    proc, target = _run_spliced_upgrade(tmp_path, with_uninstaller=False)
    out = proc.stdout + proc.stderr
    assert proc.returncode == 1, out
    assert f"FAILED: refresh {target}/uninstall.sh" in proc.stdout, out
    assert "=== Upgrade FAILED (do_upgrade returned 1) ===" in proc.stdout, out
    assert "Upgrade Complete" not in out
    assert "CALLER-REPORTED-SUCCESS" not in out
    assert (target / "uninstall.sh").read_text() == STALE
    # the failed refresh did not skip the step after it
    assert (target / "lib" / "audiobook-config.sh").read_text() == "# new cfg\n"


def test_upgrade_from_tree_with_uninstaller_reports_success(tmp_path):
    proc, target = _run_spliced_upgrade(tmp_path, with_uninstaller=True)
    out = proc.stdout + proc.stderr
    assert proc.returncode == 0, out
    assert "=== Upgrade Complete ===" in proc.stdout
    assert "CALLER-REPORTED-SUCCESS" in proc.stdout
    assert "FAILED" not in out
    assert (target / "uninstall.sh").read_bytes() == UNINSTALL.read_bytes()


# --------------------------------------------------------------------------
# dev/: removed from a managed target, only after the backup
# --------------------------------------------------------------------------
def test_backup_then_reconcile_removes_dev_and_backup_keeps_it(tmp_path):
    d = _fixture(tmp_path)
    lib = d["lib"]
    _seed_dev(lib)
    (lib / "scripts").mkdir()
    (lib / "scripts" / "audiobook-api").write_text("keep\n")
    before = {p.name: p.read_bytes() for p in (lib / "dev").iterdir()}

    # Step 1: the backup upgrade.sh always takes before do_upgrade (create_backup).
    proc = _bash(_upgrade_prelude() + f'DRY_RUN=false\ncreate_backup "{lib}"\necho "RC=$?"\n')
    assert "RC=0" in proc.stdout, proc.stdout + proc.stderr
    backups = sorted(tmp_path.glob("lib.backup.*"))
    assert len(backups) == 1, backups
    # Step 2: the reconciler do_upgrade runs at its end (enforce).
    rec = _reconcile(d, "enforce")
    assert rec.returncode == 0, rec.stdout + rec.stderr

    assert not (lib / "dev").exists(), "stale dev/ survived the upgrade's reconcile"
    assert f"removed obsolete: {lib}/dev" in rec.stdout, rec.stdout
    assert (lib / "scripts" / "audiobook-api").read_text() == "keep\n"
    saved = backups[0] / "dev"
    assert {p.name: p.read_bytes() for p in saved.iterdir()} == before
    assert _mode(saved / "auth-dev.key") == 0o600


def test_report_mode_lists_dev_but_keeps_it(tmp_path):
    d = _fixture(tmp_path)
    _seed_dev(d["lib"])
    rec = _reconcile(d, "report")
    assert (d["lib"] / "dev" / "start-dev.sh").exists()
    assert f"obsolete install-root path present: {d['lib']}/dev" in rec.stdout, rec.stdout


def test_every_do_upgrade_call_is_preceded_by_a_backup():
    """The reconciler that removes dev/ runs inside do_upgrade; both callers back up first."""
    text = UPGRADE_SH.read_text()
    body_start = text.index("do_upgrade() {")
    body_end = text.index("\n}\n", body_start)
    assert "reconcile-filesystem.sh" in text[body_start:body_end]

    main = text.rindex('do_upgrade "$PROJECT_DIR" "$TARGET_DIR"')
    main_backup = text.rindex('create_backup "$TARGET_DIR"', 0, main)
    assert "exit" not in re.sub(r"#.*", "", text[main_backup:main]).split()

    gh_start = text.index("do_github_upgrade() {")
    gh_end = text.index("\n}\n", gh_start)
    gh = text[gh_start:gh_end]
    assert gh.index('create_backup "$target"') < gh.index('do_upgrade "$release_dir" "$target"')

    calls = re.findall(r'^\s*do_upgrade "', text, re.M)
    assert len(calls) == 2, "a new do_upgrade caller must back up first and be added here"


def test_nothing_in_the_installed_app_reads_an_install_root_dev_dir():
    """If production needed a file from dev/, removing it would break the app."""
    hits = []
    for base in ("library", "lib", "scripts", "systemd", "caddy", "converter"):
        for p in (ROOT / base).rglob("*"):
            if not p.is_file() or "tests" in p.parts or "venv" in p.parts or p.suffix in {".pyc"}:
                continue
            try:
                text = p.read_text(errors="ignore")
            except OSError:
                continue
            for m in re.finditer(
                r"(?:/opt/audiobooks|LIB_DIR\}?|APP_DIR\}?|AUDIOBOOKS_HOME\}?)/dev/", text
            ):
                hits.append(f"{p.relative_to(ROOT)}:{m.group(0)}")
    assert not hits, hits
    # The one dev-key reader is gated on dev mode and only used when no key path is given.
    db = (ROOT / "library" / "auth" / "database.py").read_text()
    assert re.search(r"if self\.is_dev:\s*\n\s*# Development: key in project dev directory", db)
    example = (ROOT / "etc" / "audiobooks.conf.example").read_text()
    assert re.search(r'^AUDIOBOOKS_DEV_MODE\s*=\s*"false"', example, re.M)


# --------------------------------------------------------------------------
# install.sh: plants uninstall.sh, never dev/
# --------------------------------------------------------------------------
def _fake_project(tmp_path: Path) -> Path:
    proj = tmp_path / "project"
    for sub in ("library/backend", "lib", "converter", "docs", "etc"):
        (proj / sub).mkdir(parents=True)
    (proj / "library" / "backend" / "app.py").write_text("print('x')\n")
    (proj / "lib" / "audiobook-config.sh").write_text("# cfg\n")
    (proj / "converter" / "AAXtoMP3").write_text("#!/bin/bash\n")
    (proj / "VERSION").write_text("9.9.9\n")
    (proj / "install-manifest.json").write_text('{"version": "9.9.9"}\n')
    (proj / "docs" / "reference-system.yml").write_text("ref: 1\n")
    (proj / "etc" / "audiobooks.conf.example").write_text("# example\n")
    shutil.copy2(UNINSTALL, proj / "uninstall.sh")
    # install.sh reads its never-ship list from the sibling upgrade.sh (b0my.13)
    shutil.copy2(ROOT / "upgrade.sh", proj / "upgrade.sh")
    _seed_dev(proj)
    return proj


def _install_slice(func: str, start_marker: str, end_marker: str) -> str:
    text = INSTALL_SH.read_text()
    f = text.index(f"{func}() {{")
    start = text.index(start_marker, f)
    end = text.index(end_marker, start)
    # the slice copies trees with these helpers (bd Audiobook-Manager-b0my.13)
    helpers = ""
    for name in ("_never_ship_excludes", "_install_copy_tree"):
        h = text.index(f"{name}() {{")
        helpers += text[h : text.index("\n}\n", h) + 3]
    return helpers + text[start:end]


def test_system_install_plants_uninstaller_and_no_dev(tmp_path):
    proj = _fake_project(tmp_path)
    app = tmp_path / "opt-audiobooks"
    app.mkdir()
    body = _install_slice(
        "do_system_install", "    # Install library files\n", "    # Fix ownership"
    )
    script = (
        'RED="" GREEN="" BLUE="" YELLOW="" NC=""\n'
        'sudo() { "$@"; }\n'  # the slice's privileged copies, run unprivileged into tmp
        f'SCRIPT_DIR="{proj}"\nAPP_DIR="{app}"\n' + body + 'echo "DONE"\n'
    )
    proc = _bash(script)
    assert "DONE" in proc.stdout and proc.stderr == "", proc.stdout + proc.stderr
    assert (app / "uninstall.sh").read_bytes() == (proj / "uninstall.sh").read_bytes()
    assert _mode(app / "uninstall.sh") == 0o755
    assert (app / "install-manifest.json").exists()
    assert (app / "library" / "backend" / "app.py").exists(), "slice did not run the copy"
    assert not (app / "dev").exists(), "install.sh copied dev/ into a production target"


def test_user_install_plants_manifest_uninstaller_and_no_dev(tmp_path):
    proj = _fake_project(tmp_path)
    lib = tmp_path / "home" / ".local" / "lib" / "audiobooks"
    cfg = tmp_path / "home" / ".config" / "audiobooks"
    lib.mkdir(parents=True)
    cfg.mkdir(parents=True)
    body = _install_slice(
        "do_user_install", "    # Install library files\n", "    # Remove copied project venv"
    )
    script = (
        'RED="" GREEN="" BLUE="" YELLOW="" NC=""\n'
        f'SCRIPT_DIR="{proj}"\nLIB_DIR="{lib}"\nCONFIG_DIR="{cfg}"\n' + body + 'echo "DONE"\n'
    )
    proc = _bash(script)
    assert "DONE" in proc.stdout and proc.stderr == "", proc.stdout + proc.stderr
    assert (lib / "uninstall.sh").read_bytes() == (proj / "uninstall.sh").read_bytes()
    assert _mode(lib / "uninstall.sh") == 0o755
    # the reconciler's obsolete-path purge needs VERSION + install-manifest.json
    assert (lib / "install-manifest.json").exists() and (lib / "VERSION").exists()
    assert not (lib / "dev").exists()


def test_manifest_json_matches_what_the_installers_install():
    m = json.loads(MANIFEST_JSON.read_text())
    uninst = next(s for s in m["management_scripts"] if s["name"] == "uninstall.sh")
    assert uninst["install_path"] == f"{m['install_dir']}/uninstall.sh"
    for sh in (INSTALL_SH, UPGRADE_SH):
        assert "uninstall.sh" in sh.read_text()

    listed = {Path(p).name for b in m["binaries"] for p in b["paths"]}
    aliases = _bash(
        "eval \"$(sed -n '/^declare -A SCRIPT_ALIASES=(/,/^)/p' upgrade.sh)\"; "
        'printf "%s\\n" "${SCRIPT_ALIASES[@]}"',
        cwd=ROOT,
    ).stdout.split()
    assert aliases, "could not read SCRIPT_ALIASES"
    linked = set(aliases) | {p.name for p in (ROOT / "scripts").glob("audiobook-*")}
    assert linked - listed == set(), (
        f"linked by the installers but missing from install-manifest.json: {sorted(linked - listed)}"
    )


def test_readme_removal_commands_name_real_scripts_and_flags():
    """Every README "**Removal:**" command runs a script that exists, from the directory
    the command cds into, and that script accepts the flag the command passes."""
    readme = (ROOT / "README.md").read_text()
    lines = [ln for ln in readme.splitlines() if ln.startswith("**Removal:**")]
    assert lines, "no Removal lines found"
    checked = 0
    for line in lines:
        for cmd in re.findall(r"`([^`]+)`", line):
            cwd = ROOT
            for part in (p.strip() for p in cmd.split("&&")):
                words = part.split()
                if words[:1] == ["cd"]:
                    cwd = cwd / words[1]
                    continue
                for i, w in enumerate(words):
                    if w.startswith("./") and w.endswith(".sh"):
                        script = cwd / w
                        assert script.is_file(), f"{line!r}: {script} does not exist"
                        for flag in (x for x in words[i + 1 :] if x.startswith("--")):
                            assert flag in script.read_text(), f"{script} has no {flag}"
                        checked += 1
    assert checked, "no script command found in the Removal lines"


_UNIT_SUFFIXES = (".service", ".timer", ".path", ".target")


def test_manifest_services_match_the_units_install_sh_installs():
    """install.sh copies every systemd/*.service|timer|path|target (the target separately);
    install-manifest.json "services" must name exactly those. The other files in systemd/
    are not units: *.conf.example drop-ins (installed as <unit>.service.d/derive-secrets.conf
    only on a host with derive-service-secret) and the tmpfiles.d config (listed under
    config_files at its installed path)."""
    text = INSTALL_SH.read_text()
    loop = re.search(r'for service_file in ((?:"\$\{SCRIPT_DIR\}/systemd/"\*\.\w+ ?)+); do', text)
    assert loop, "install.sh unit-install loop not found"
    globbed = tuple("." + s for s in re.findall(r"\*\.(\w+)", loop.group(1)))
    assert set(globbed) == set(_UNIT_SUFFIXES), globbed

    files = sorted(p.name for p in (ROOT / "systemd").iterdir() if p.is_file())
    units = {f for f in files if f.endswith(_UNIT_SUFFIXES)}
    others = [f for f in files if f not in units]
    unaccounted = [
        f for f in others if not (f.endswith(".conf.example") or f == "audiobooks-tmpfiles.conf")
    ]
    assert not unaccounted, f"systemd/ files this test does not know how to classify: {unaccounted}"

    m = json.loads(MANIFEST_JSON.read_text())
    listed = [s["name"] for s in m["services"]]
    assert len(listed) == len(set(listed)), "duplicate entries in services"
    assert set(listed) == units, (
        f"missing from install-manifest.json services: {sorted(units - set(listed))}; "
        f"listed but not in systemd/: {sorted(set(listed) - units)}"
    )
    for s in m["services"]:
        assert s["expected_state"] in {"active", "inactive"}, s
    assert "/etc/tmpfiles.d/audiobooks.conf" in {c["path"] for c in m["config_files"]}
    assert "/etc/tmpfiles.d/audiobooks.conf" in text  # where install.sh puts it


# --------------------------------------------------------------------------
# uninstall.sh
# --------------------------------------------------------------------------
def _populate_user_install(home: Path) -> dict[str, Path]:
    app = home / ".local" / "lib" / "audiobooks"
    bindir = home / ".local" / "bin"
    units = home / ".config" / "systemd" / "user"
    data = home / "Audiobooks" / "Library"
    for p in (app / "scripts", bindir, units / "audiobook-b49-fake.service.d", data):
        p.mkdir(parents=True, exist_ok=True)
    _seed_dev(app)
    (app / "scripts" / "audiobook-scan").write_text("#!/bin/bash\n")
    (app / "scripts" / "sampler-burst.sh").write_text("#!/bin/bash\n")
    (bindir / "audiobook-scan").symlink_to(app / "scripts" / "audiobook-scan")
    (bindir / "sampler-burst").symlink_to(app / "scripts" / "sampler-burst.sh")
    (bindir / "other-tool").symlink_to("/usr/bin/true")
    (bindir / "sampler-notes").write_text("not ours\n")
    (units / "audiobook-b49-fake.service").write_text("[Unit]\n")
    (units / "audiobook-b49-fake.service.d" / "x.conf").write_text("[Unit]\n")
    (data / "book.opus").write_bytes(b"OPUS")
    rt = runtime_root(home)
    (rt / "audiobook-staging").mkdir()
    (rt / "audiobook-staging" / "part").write_text("x\n")
    (rt / "audiobook-worker-123.tmp").write_text("x\n")  # not a known path: the catch-all glob
    (rt / "unrelated-file").write_text("keep\n")
    return {"app": app, "bin": bindir, "units": units, "data": data, "rt": rt}


def _assert_install_gone(p: dict[str, Path], result) -> None:
    out = result.stdout + result.stderr
    assert result.returncode == 0, out
    assert not p["app"].exists(), out
    assert not (p["bin"] / "audiobook-scan").is_symlink()
    assert not (p["bin"] / "sampler-burst").is_symlink(), (
        "unprefixed alias link into the app dir survived"
    )
    assert (p["bin"] / "other-tool").is_symlink(), (
        "removed a link that does not point into the app dir"
    )
    assert (p["bin"] / "sampler-notes").read_text() == "not ours\n"
    assert not (p["units"] / "audiobook-b49-fake.service").exists()
    assert not (p["units"] / "audiobook-b49-fake.service.d").exists()
    assert not (p["rt"] / "audiobook-staging").exists(), (
        "runtime sweep did not use the runtime root"
    )
    assert not (p["rt"] / "audiobook-worker-123.tmp").exists(), "catch-all runtime sweep missed it"
    assert (p["rt"] / "unrelated-file").read_text() == "keep\n"


def test_user_uninstall_keep_data_removes_install_dev_and_links_keeps_data(tmp_path):
    home = tmp_path / "home"
    home.mkdir()
    p = _populate_user_install(home)
    result = _run_uninstall(home, "--keep-data")
    _assert_install_gone(p, result)
    assert (p["data"] / "book.opus").read_bytes() == b"OPUS", "--keep-data deleted audiobook data"


def test_user_uninstall_delete_data_removes_data_too(tmp_path):
    home = tmp_path / "home"
    home.mkdir()
    p = _populate_user_install(home)
    result = _run_uninstall(home, "--delete-data")
    _assert_install_gone(p, result)
    assert not p["data"].exists()


def test_invalid_runtime_root_refuses_before_removing_anything(tmp_path):
    if "AUDIOBOOKS_UNINSTALL_TMP_ROOT" not in UNINSTALL.read_text():
        pytest.fail("uninstall.sh lacks AUDIOBOOKS_UNINSTALL_TMP_ROOT; refusing to sweep real /tmp")
    home = tmp_path / "home"
    app = home / ".local" / "lib" / "audiobooks"
    app.mkdir(parents=True)
    (app / "marker").write_text("x\n")
    env = {k: v for k, v in os.environ.items() if not k.startswith("AUDIOBOOKS_")}
    env["PATH"] = stubbed_path(systemctl_stub(tmp_path)[0])
    _no_user_bus(env, tmp_path)
    for bad in ("relative/tmp", f"{tmp_path}/../tmp", f"{tmp_path}/does-not-exist"):
        env.update(HOME=str(home), AUDIOBOOKS_UNINSTALL_TMP_ROOT=bad)
        proc = subprocess.run(
            ["bash", str(UNINSTALL), "--user", "--force", "--keep-data"],
            capture_output=True,
            text=True,
            env=env,
            check=False,
            timeout=60,
        )
        assert proc.returncode == 1, (bad, proc.stdout + proc.stderr)
        assert "AUDIOBOOKS_UNINSTALL_TMP_ROOT" in proc.stderr
        assert (app / "marker").exists(), f"removed files despite invalid runtime root {bad}"


def _source_uninstall() -> str:
    text = UNINSTALL.read_text()
    if "UNINSTALL_SH_SOURCE_ONLY" not in text:
        # Sourcing a script without the guard would run a real uninstall.
        pytest.fail("uninstall.sh has no UNINSTALL_SH_SOURCE_ONLY guard; refusing to source it")
    return f'UNINSTALL_SH_SOURCE_ONLY=1 source "{UNINSTALL}"\n'


def _caddy_tree(tmp_path: Path, foreign_pages: bool = False) -> Path:
    caddy = tmp_path / "caddy"
    (caddy / "conf.d").mkdir(parents=True)
    (caddy / "conf.d" / "audiobooks.conf").write_text(":8084 {}\n")
    (caddy / "conf.d" / "other-site.conf").write_text(":9999 {}\n")
    (caddy / "Caddyfile").write_text("import conf.d/*\n")
    for page in ("maintenance.html", "unavailable.html"):
        src = (ROOT / "caddy" / page).read_text()
        (caddy / page).write_text("<title>Someone Else</title>\n" if foreign_pages else src)
    status = '{"note": "other"}\n' if foreign_pages else '{"running": true, "stage": "upgrading"}\n'
    (caddy / "upgrade-status.json").write_text(status)
    return caddy


def test_uninstall_removes_this_apps_caddy_files_only(tmp_path):
    caddy = _caddy_tree(tmp_path)
    proc = _bash(
        _source_uninstall() + 'DRY_RUN=false\nremove_caddy_files ""\necho "RC=$?"\n',
        {"AUDIOBOOKS_CADDY_DIR": str(caddy)},
    )
    assert "RC=0" in proc.stdout, proc.stdout + proc.stderr
    for gone in (
        "conf.d/audiobooks.conf",
        "maintenance.html",
        "unavailable.html",
        "upgrade-status.json",
    ):
        assert not (caddy / gone).exists(), gone
    for kept in ("conf.d/other-site.conf", "Caddyfile"):
        assert (caddy / kept).exists(), kept


def test_uninstall_keeps_caddy_pages_that_are_not_this_apps(tmp_path):
    caddy = _caddy_tree(tmp_path, foreign_pages=True)
    proc = _bash(
        _source_uninstall() + 'DRY_RUN=false\nremove_caddy_files ""\n',
        {"AUDIOBOOKS_CADDY_DIR": str(caddy)},
    )
    assert not (caddy / "conf.d" / "audiobooks.conf").exists()
    for kept in ("maintenance.html", "unavailable.html", "upgrade-status.json"):
        assert (caddy / kept).exists(), (kept, proc.stdout)


def test_unsafe_caddy_dir_is_ignored(tmp_path):
    proc = _bash(
        _source_uninstall() + "_resolve_caddy_dir\n",
        {"AUDIOBOOKS_CADDY_DIR": "etc/caddy; rm -rf x"},
    )
    assert proc.stdout.strip().splitlines()[-1] == "/etc/caddy"
    assert "Ignoring unsafe AUDIOBOOKS_CADDY_DIR" in proc.stdout


# Caddy reload outcome: the systemctl stub decides what systemctl reports.
#   scenario -> (stub env, uninstall.sh line, install.sh/upgrade.sh line, reload attempted)
_CADDY_UNIT = "caddy.service enabled enabled"
_CADDY_SCENARIOS = {
    "reloaded": (
        {"SYSTEMCTL_STUB_UNIT_FILES": _CADDY_UNIT, "SYSTEMCTL_STUB_ACTIVE": "1"},
        "[INFO] caddy reloaded",
        "Caddy: reloaded",
        True,
    ),
    "reload-failed": (
        {
            "SYSTEMCTL_STUB_UNIT_FILES": _CADDY_UNIT,
            "SYSTEMCTL_STUB_ACTIVE": "1",
            "SYSTEMCTL_STUB_RELOAD_RC": "1",
        },
        "[WARNING] caddy reload failed",
        "Warning: caddy reload failed",
        True,
    ),
    "not-running": (
        {"SYSTEMCTL_STUB_UNIT_FILES": _CADDY_UNIT, "SYSTEMCTL_STUB_ACTIVE": "0"},
        "caddy is not running — not reloaded",
        "Caddy: not running — not reloaded",
        False,
    ),
    "no-unit": (
        {"SYSTEMCTL_STUB_UNIT_FILES": ""},
        "No caddy unit — nothing to reload",
        "Caddy: no caddy unit — nothing to reload",
        False,
    ),
}
# sudo as a shell function: runs the command unprivileged (systemctl resolves to the stub)
# and refuses any argument under /etc, so a slice can never write the real Caddy dir.
_FAKE_SUDO = (
    'sudo() { local a; for a in "$@"; do [[ "$a" == /etc/* ]] && { echo "SUDO-REFUSED $a"; '
    'return 1; }; done; "$@"; }\n'
)


def _stub_env(tmp_path: Path, scenario: str, caddy: Path | None = None) -> tuple[dict, Path]:
    bindir, log = systemctl_stub(tmp_path)
    (bindir / "caddy").write_text(
        "#!/bin/bash\n# stub: install.sh only tests for its presence\nexit 0\n"
    )
    (bindir / "caddy").chmod(0o755)
    env = {"PATH": stubbed_path(bindir), **_CADDY_SCENARIOS[scenario][0]}
    if caddy is not None:
        # install.sh falls back to /etc/caddy for a path outside this pattern
        assert re.fullmatch(r"/[A-Za-z0-9._/-]+", str(caddy)), caddy
        env["AUDIOBOOKS_CADDY_DIR"] = str(caddy)
    return env, log


def _reloads(log: Path) -> list[str]:
    calls = log.read_text().splitlines() if log.exists() else []
    return [c for c in calls if c.split()[:1] == ["reload"]]


@pytest.mark.parametrize("scenario", sorted(_CADDY_SCENARIOS))
def test_uninstall_logs_the_real_caddy_reload_outcome(tmp_path, scenario):
    caddy = _caddy_tree(tmp_path)
    env, log = _stub_env(tmp_path, scenario, caddy)
    proc = _bash(
        _source_uninstall()
        + 'RED="" GREEN="" BLUE="" YELLOW="" CYAN="" BOLD="" DIM="" NC=""\n'
        + '_sudo() { "$@"; }\n'
        + 'DRY_RUN=false\nremove_caddy_files "sudo"\necho "RC=$?"\n',
        env,
    )
    out = proc.stdout + proc.stderr
    _, uninstall_line, _, reload_attempted = _CADDY_SCENARIOS[scenario]
    assert "RC=0" in proc.stdout, out  # a failed reload never aborts the uninstall
    assert uninstall_line in proc.stdout, out
    others = {s[1] for k, s in _CADDY_SCENARIOS.items() if k != scenario}
    assert not [o for o in others if o in proc.stdout], out
    assert not (caddy / "conf.d" / "audiobooks.conf").exists()
    assert bool(_reloads(log)) is reload_attempted, log.read_text() if log.exists() else ""


def _install_caddy_block() -> str:
    text = INSTALL_SH.read_text()
    f = text.index("do_system_install() {")
    start = text.index("        # Install Caddy maintenance page (if Caddy is installed)\n", f)
    end = text.index("        # Reconcile UFW rules for the audiobook stack", start)
    return "caddy_block() {\n" + text[start:end] + "}\n"


@pytest.mark.parametrize("scenario", sorted(_CADDY_SCENARIOS))
def test_install_reports_the_real_caddy_reload_outcome(tmp_path, scenario):
    caddy = tmp_path / "caddy"
    caddy.mkdir()
    env, log = _stub_env(tmp_path, scenario, caddy)
    text = INSTALL_SH.read_text()
    helper = re.search(r"^reload_caddy_report\(\) \{\n.*?^\}\n", text, re.M | re.S)
    assert helper, "install.sh has no reload_caddy_report"
    proc = _bash(
        'RED="" GREEN="" BLUE="" YELLOW="" NC=""\n'
        + _FAKE_SUDO
        + f'SCRIPT_DIR="{ROOT}"\nCONFIG_DIR="{tmp_path}/no-config"\n'
        + helper.group(0)
        + _install_caddy_block()
        + 'caddy_block\necho "RC=$?"\n',
        env,
    )
    out = proc.stdout + proc.stderr
    _, _, line, reload_attempted = _CADDY_SCENARIOS[scenario]
    assert "SUDO-REFUSED" not in out, out
    assert "RC=0" in proc.stdout, out
    assert (caddy / "conf.d" / "audiobooks.conf").exists(), "slice did not install the site"
    assert line in proc.stdout, out
    others = {s[2] for k, s in _CADDY_SCENARIOS.items() if k != scenario}
    assert not [o for o in others if o in proc.stdout], out
    assert bool(_reloads(log)) is reload_attempted


@pytest.mark.parametrize("scenario", sorted(_CADDY_SCENARIOS))
def test_upgrade_reports_the_real_caddy_reload_outcome(tmp_path, scenario):
    env, log = _stub_env(tmp_path, scenario)
    proc = _bash(_upgrade_prelude() + _FAKE_SUDO + 'reload_caddy_report\necho "RC=$?"\n', env)
    out = proc.stdout + proc.stderr
    _, _, line, reload_attempted = _CADDY_SCENARIOS[scenario]
    assert "RC=0" in proc.stdout, out
    assert line in proc.stdout, out
    assert bool(_reloads(log)) is reload_attempted
    text = UPGRADE_SH.read_text()
    body = text[text.index("do_upgrade() {") :]
    body = body[: body.index("\n}\n")]
    assert 'if [[ "$caddy_changed" == "true" ]]; then\n                reload_caddy_report' in body
    assert "systemctl reload caddy" not in body


def test_system_uninstall_wires_caddy_and_alias_links():
    text = UNINSTALL.read_text()
    body = text[text.index("do_system_uninstall() {") :]
    body = body[: body.index("\n}\n")]
    assert 'remove_bin_symlinks "/usr/local/bin" "sudo" "/opt/audiobooks"' in body
    assert 'remove_caddy_files "sudo"' in body


# --------------------------------------------------------------------------
# Every deletion in the installers is guarded (guard-rm.py does not see `_sudo rm`)
# --------------------------------------------------------------------------
_RM_CMD = re.compile(
    r"(?:^|[;&|(]\s*|\bthen\s+|\bdo\s+|(?:command\s+)?(?:_?sudo|\$\{?use_sudo\}?|\$\{?sudo_prefix\}?|"
    r"\$\{?USE_SUDO\}?|\$\{?use_sudo_fresh\}?)\s+)rm\s+(?P<args>[^;&|#]*)"
)


def _unguarded_rm(path: Path) -> list[str]:
    bad = []
    for n, line in enumerate(path.read_text().splitlines(), 1):
        code = line.strip()
        if code.startswith("#") or code.startswith("echo") or code.startswith("log_"):
            continue
        for m in _RM_CMD.finditer(code):
            for tok in m.group("args").split():
                if tok.startswith("-") or tok in {"2>/dev/null", ">/dev/null", "||", "true"}:
                    continue
                if tok.startswith(">") or tok.startswith("2>"):
                    continue
                t = tok.strip("\"'")
                if (t.startswith("${") and ":?" in t) or (t.startswith("/") and "$" not in t):
                    continue
                bad.append(f"{path.name}:{n}: {code}")
                break
    return bad


@pytest.mark.parametrize("script", ["uninstall.sh", "install.sh"])
def test_every_rm_in_installer_scripts_is_guarded(script):
    assert _unguarded_rm(ROOT / script) == []


def test_rm_scanner_flags_an_unguarded_sudo_rm(tmp_path):
    probe = tmp_path / "probe.sh"
    probe.write_text('_sudo rm -rf "$target"\nsudo rm -f "${ok:?}"\nrm -f /literal/path\n')
    assert _unguarded_rm(probe) == ['probe.sh:1: _sudo rm -rf "$target"']
