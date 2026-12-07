"""Retry-with-backoff state for scripts/download-new-audiobooks (bd Audiobook-Manager-817n).

The pure decision functions live in lib/download-retry.sh and are driven here
through a bash subprocess with fixed timestamps. One integration test runs the
real downloader against a stub ``audible`` and temp AUDIOBOOKS_* directories.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

REPO = Path(__file__).resolve().parents[2]
HELPER = REPO / "scripts" / "download-retry-lib.sh"
DOWNLOADER = REPO / "scripts" / "download-new-audiobooks"
DAY = 86400
T0 = 1_800_000_000


def sh(script: str, cwd: Path) -> subprocess.CompletedProcess[str]:
    env = {"PATH": os.environ["PATH"], "HOME": str(cwd)}
    return subprocess.run(
        ["bash", "-c", f'source "{HELPER}"\n{script}'],
        env=env,
        cwd=cwd,
        capture_output=True,
        text=True,
        timeout=30,
    )


def ok(script: str, cwd: Path) -> str:
    proc = sh(script, cwd)
    assert proc.returncode == 0, proc.stderr
    return proc.stdout


def select(tmp: Path, candidates: list[str], now: int, cap: int = 2) -> list[tuple[str, str]]:
    (tmp / "cand.txt").write_text("".join(f"{a}\n" for a in sorted(candidates)))
    out = ok(f"dr_select cand.txt state.tsv stamp {now} {cap}", tmp)
    return [tuple(line.split("\t")) for line in out.splitlines()]  # type: ignore[misc]


def fail(tmp: Path, asin: str, now: int, reason: str = "LicenseDenied") -> None:
    ok(f"dr_record_failure state.tsv {asin} {now} '{reason}'", tmp)


def due_in_days(count: int) -> int:
    return min(30, 2 ** (count - 1))


def test_first_failure_is_not_due_before_one_day_and_is_after(tmp_path: Path):
    fail(tmp_path, "B000000001", T0)
    assert select(tmp_path, ["B000000001"], T0 + DAY - 1) == []
    assert select(tmp_path, ["B000000001"], T0 + DAY) == [("B000000001", "retry")]


def test_state_records_count_time_and_reason(tmp_path: Path):
    fail(tmp_path, "B000000001", T0, "CustomerThrottled")
    fail(tmp_path, "B000000001", T0 + 5, "no file")
    row = (tmp_path / "state.tsv").read_text().strip().split("\t")
    assert row == ["B000000001", "2", str(T0 + 5), "no file"]


def test_backoff_doubles_per_consecutive_failure_and_caps_at_30_days(tmp_path: Path):
    for n in range(1, 9):
        fail(tmp_path, "B000000001", T0)
        wait = due_in_days(n) * DAY
        assert select(tmp_path, ["B000000001"], T0 + wait - 1) == [], f"failure {n}"
        assert select(tmp_path, ["B000000001"], T0 + wait) == [("B000000001", "retry")], (
            f"failure {n}"
        )
    assert [due_in_days(n) for n in range(1, 9)] == [1, 2, 4, 8, 16, 30, 30, 30]


def test_reason_is_one_clean_line(tmp_path: Path):
    fail(tmp_path, "B000000001", T0, "bad\treason\nwith newline")
    lines = (tmp_path / "state.tsv").read_text().splitlines()
    assert len(lines) == 1 and len(lines[0].split("\t")) == 4


def test_at_most_two_retries_per_run_and_oldest_due_first(tmp_path: Path):
    asins = [f"B00000000{i}" for i in range(1, 6)]
    for i, a in enumerate(asins):
        fail(tmp_path, a, T0 + i)  # B...1 is the oldest
    got = select(tmp_path, asins, T0 + 10 * DAY)
    assert got == [("B000000001", "retry"), ("B000000002", "retry")]


def test_retry_batch_runs_once_per_day(tmp_path: Path):
    asins = ["B000000001", "B000000002", "B000000003"]
    for a in asins:
        fail(tmp_path, a, T0)
    now = T0 + 5 * DAY
    assert len(select(tmp_path, asins, now)) == 2
    ok(f"dr_stamp_batch stamp {now}", tmp_path)
    assert select(tmp_path, asins, now + DAY - 1) == []
    assert select(tmp_path, asins, now + DAY) != []


def test_new_books_are_never_capped_and_do_not_use_the_retry_budget(tmp_path: Path):
    retries = ["B000000001", "B000000002", "B000000003"]
    for a in retries:
        fail(tmp_path, a, T0)
    new = [f"N00000000{i}" for i in range(1, 6)]
    got = select(tmp_path, new + retries, T0 + 5 * DAY)
    assert [a for a, k in got if k == "new"] == sorted(new)
    assert len([a for a, k in got if k == "retry"]) == 2
    ok(f"dr_stamp_batch stamp {T0 + 5 * DAY}", tmp_path)
    again = select(tmp_path, new + retries, T0 + 5 * DAY + 60)
    assert [k for _, k in again] == ["new"] * 5


def test_success_removes_the_entry(tmp_path: Path):
    fail(tmp_path, "B000000001", T0)
    fail(tmp_path, "B000000002", T0)
    ok("dr_record_success state.tsv B000000001", tmp_path)
    assert select(tmp_path, ["B000000001"], T0) == [("B000000001", "new")]
    assert (tmp_path / "state.tsv").read_text().startswith("B000000002\t")


def test_failure_writes_atomically_without_leftovers(tmp_path: Path):
    fail(tmp_path, "B000000001", T0)
    fail(tmp_path, "B000000002", T0)
    assert sorted(p.name for p in tmp_path.iterdir()) == ["state.tsv"]


def test_migration_imports_due_entries_and_renames_old_file(tmp_path: Path):
    old = tmp_path / "skip.txt"
    asins = [f"B00000000{i}" for i in range(1, 5)]
    old.write_text("".join(f"{a}\n" for a in asins) + "\n")
    ok(f"dr_migrate skip.txt state.tsv {T0}", tmp_path)
    assert not old.exists()
    assert (tmp_path / "skip.txt.migrated").read_text().split() == asins
    rows = [r.split("\t") for r in (tmp_path / "state.tsv").read_text().splitlines()]
    assert [r[0] for r in rows] == asins
    assert all(r[1] == "1" and r[3] == "migrated from skip list" for r in rows)
    # due now, but the pacing cap spreads them out
    assert len([1 for _, k in select(tmp_path, asins, T0) if k == "retry"]) == 2


def test_migration_does_nothing_when_state_exists_or_old_is_absent(tmp_path: Path):
    ok(f"dr_migrate skip.txt state.tsv {T0}", tmp_path)
    assert not (tmp_path / "state.tsv").exists()
    (tmp_path / "skip.txt").write_text("B000000001\n")
    fail(tmp_path, "B000000009", T0)
    ok(f"dr_migrate skip.txt state.tsv {T0}", tmp_path)
    assert (tmp_path / "skip.txt").exists()
    assert "B000000001" not in (tmp_path / "state.tsv").read_text()


def test_stats_report_waiting_due_and_next_due(tmp_path: Path):
    fail(tmp_path, "B000000001", T0)  # due T0+1d
    fail(tmp_path, "B000000002", T0 + DAY)  # due T0+2d
    (tmp_path / "cand.txt").write_text("B000000001\nB000000002\n")
    out = ok(f"dr_stats state.tsv cand.txt {T0 + DAY}", tmp_path).strip()
    assert out == f"waiting=2 due=1 next_due={T0 + 2 * DAY}"


def test_prune_drops_entries_no_longer_missing(tmp_path: Path):
    fail(tmp_path, "B000000001", T0)
    fail(tmp_path, "B000000002", T0)
    (tmp_path / "cand.txt").write_text("B000000002\n")
    ok("dr_prune state.tsv cand.txt", tmp_path)
    assert (tmp_path / "state.tsv").read_text().startswith("B000000002\t")


def test_reason_from_log_picks_the_error_class(tmp_path: Path):
    log = tmp_path / "log"
    log.write_text("old line\nnoise\nerror: LicenseDenied for item\nmore\n")
    assert ok("dr_reason_from_log log 1", tmp_path).strip() == "LicenseDenied"
    assert ok("dr_reason_from_log log 3", tmp_path).strip() == "no file"


# ---------------------------------------------------------------------------
# Integration: the real downloader against a stub audible
# ---------------------------------------------------------------------------

STUB = """#!/bin/bash
# stub audible: never calls its own name
case "$1" in
  library)
    out=""
    while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
    printf 'asin\\ttitle\\truntime_length_min\\n' >"$out"
    for a in $STUB_LIBRARY; do printf '%s\\t%s\\t60\\n' "$a" "${STUB_TITLE:-Book $a}" >>"$out"; done
    ;;
  api)
    # library content types, one page; a podcast ASIN is in STUB_PODCASTS
    [ -n "$STUB_API_FAIL" ] && { echo "error: api unavailable" >&2; exit 1; }
    page=1
    for x in "$@"; do case "$x" in page=*) page="${x#page=}" ;; esac; done
    printf '{"items": ['
    sep=""
    if [ "$page" = 1 ]; then
      for a in $STUB_LIBRARY; do
        t=Product; d=SinglePartBook
        case " $STUB_PODCASTS " in *" $a "*) t=Podcast; d=PodcastEpisode ;; esac
        case " $STUB_SHOWS " in *" $a "*) t=Show; d=Periodical ;; esac
        printf '%s{"asin": "%s", "content_type": "%s", "content_delivery_type": "%s"}' "$sep" "$a" "$t" "$d"
        sep=", "
      done
    fi
    printf ']}\n'
    ;;
  download)
    asin=""; prev=""
    for x in "$@"; do [ "$prev" = "--asin" ] && asin="$x"; prev="$x"; done
    echo "$asin" >>"$STUB_CALLS"
    case " $STUB_FAIL " in
      *" $asin "*) echo "error: LicenseDenied" >&2 ;;
      *) head -c 200000 /dev/zero >"$STUB_SOURCES/${asin}_Book.aaxc" ;;
    esac
    ;;
esac
exit 0
"""


def run_downloader(
    tmp: Path,
    library: list[str],
    fail_asins: list[str],
    extra_env: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    bindir = tmp / "bin"
    bindir.mkdir(exist_ok=True)
    stub = bindir / "audible-stub"
    stub.write_text(STUB)
    stub.chmod(0o755)
    notify = bindir / "notify-send"
    notify.write_text("#!/bin/bash\nexit 0\n")
    notify.chmod(0o755)
    data = tmp / "data"
    var = tmp / "var"
    for d in (data / "Sources", data / "Library", data / "logs", var / ".run"):
        d.mkdir(parents=True, exist_ok=True)
    env = {
        "PATH": f"{bindir}:{os.environ['PATH']}",
        "HOME": str(tmp),
        "AUDIOBOOKS_HOME": str(REPO),
        "AUDIOBOOKS_DATA": str(data),
        "AUDIOBOOKS_SOURCES": str(data / "Sources"),
        "AUDIOBOOKS_LIBRARY": str(data / "Library"),
        "AUDIOBOOKS_LOGS": str(data / "logs"),
        "AUDIOBOOKS_VAR_DIR": str(var),
        "AUDIOBOOKS_RUN_DIR": str(var / ".run"),
        "AUDIOBOOKS_AUDIBLE_CMD": str(stub),
        "AUDIOBOOKS_DOWNLOAD_DELAY": "0",
        "AUDIOBOOKS_TMPFS_THRESHOLD": "101",
        # never the host's own setting: an empty value would fall through to
        # the installed config, which may name a live browser profile
        "AUDIOBOOKS_BROWSER_PROFILE": str(tmp / "no-browser-profile"),
        "AUDIOBOOKS_BROWSER_DOWNLOAD_CMD": str(tmp / "no-browser-cmd"),
        "STUB_LIBRARY": " ".join(library),
        "STUB_FAIL": " ".join(fail_asins),
        "STUB_CALLS": str(tmp / "calls.txt"),
        "STUB_SOURCES": str(data / "Sources"),
        **(extra_env or {}),
    }
    return subprocess.run(
        ["bash", str(DOWNLOADER)], env=env, capture_output=True, text=True, timeout=60, cwd=tmp
    )


def calls(tmp: Path) -> list[str]:
    p = tmp / "calls.txt"
    return p.read_text().split() if p.exists() else []


def test_downloader_backs_off_instead_of_banning_and_migrates(tmp_path: Path):
    library = ["B000000001", "B000000002", "B000000003", "B000000004"]
    var = tmp_path / "var"
    var.mkdir()
    (var / "audiobook-skip-list.txt").write_text("B000000002\nB000000003\nB000000004\n")

    cap2 = {"AUDIOBOOKS_DOWNLOAD_RETRY_PER_DAY": "2"}
    proc = run_downloader(tmp_path, library, ["B000000001", "B000000002"], cap2)
    assert proc.returncode == 0, proc.stdout + proc.stderr

    # old list renamed, never deleted; nothing re-created under the old name
    assert not (var / "audiobook-skip-list.txt").exists()
    assert (var / "audiobook-skip-list.txt.migrated").exists()

    # the new book was tried; of the 3 migrated books at most 2 were retried
    tried = set(calls(tmp_path))
    assert "B000000001" in tried
    assert len(tried - {"B000000001"}) == 2
    assert (tmp_path / "data" / "Sources").glob("*.aaxc")

    state = {
        r.split("\t")[0]: r.split("\t")
        for r in (var / "audiobook-download-retry.tsv").read_text().splitlines()
    }
    assert state["B000000001"][1] == "1" and state["B000000001"][3] == "LicenseDenied"
    assert "B000000002" in state  # failed again, still tracked (count 2), not banned
    assert state["B000000002"][1] == "2"

    # second run the same day: no retry batch; only never-failed books are tried
    (tmp_path / "calls.txt").unlink()
    proc = run_downloader(tmp_path, library, ["B000000001", "B000000002"], cap2)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert calls(tmp_path) == []
    assert "waiting" in (tmp_path / "data" / "logs" / "audiobook_downloader.log").read_text()


def test_default_pace_retries_ten_books_a_day(tmp_path: Path):
    # A 2-4 week rescue window before a provider cutoff: the default pace
    # clears a backlog of dozens in days, not months.
    backlog = [f"B0000001{n:02d}" for n in range(12)]
    var = tmp_path / "var"
    var.mkdir()
    (var / "audiobook-skip-list.txt").write_text("\n".join(backlog) + "\n")

    proc = run_downloader(tmp_path, backlog, fail_asins=[])
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert len(calls(tmp_path)) == 10


def test_retry_pace_follows_the_installation_setting(tmp_path: Path):
    backlog = [f"B0000002{n:02d}" for n in range(12)]
    var = tmp_path / "var"
    var.mkdir()
    (var / "audiobook-skip-list.txt").write_text("\n".join(backlog) + "\n")

    proc = run_downloader(
        tmp_path, backlog, fail_asins=[], extra_env={"AUDIOBOOKS_DOWNLOAD_RETRY_PER_DAY": "4"}
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert len(calls(tmp_path)) == 4


def test_bad_pace_setting_falls_back_to_default(tmp_path: Path):
    backlog = [f"B0000003{n:02d}" for n in range(12)]
    var = tmp_path / "var"
    var.mkdir()
    (var / "audiobook-skip-list.txt").write_text("\n".join(backlog) + "\n")

    proc = run_downloader(
        tmp_path, backlog, fail_asins=[], extra_env={"AUDIOBOOKS_DOWNLOAD_RETRY_PER_DAY": "ten"}
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert len(calls(tmp_path)) == 10
    log = (tmp_path / "data" / "logs" / "audiobook_downloader.log").read_text()
    assert "not a positive whole number" in log


def test_podcasts_are_never_downloaded_and_leave_the_retry_state(tmp_path: Path):
    # Operator order 2026-12-06: stop downloading podcasts. Episodes carry a
    # runtime, so the old empty-runtime filter let them through.
    var = tmp_path / "var"
    var.mkdir()
    (var / "audiobook-download-retry.tsv").write_text("P000000009\t2\t1\tLicenseDenied\n")
    library = ["B000000001", "P000000001", "P000000009"]
    env = {"STUB_PODCASTS": "P000000001 P000000009"}
    proc = run_downloader(tmp_path, library, [], env)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert calls(tmp_path) == ["B000000001"]
    assert "P000000009" not in (var / "audiobook-download-retry.tsv").read_text()
    log = (tmp_path / "data" / "logs" / "audiobook_downloader.log").read_text()
    assert "Podcasts and shows skipped: 2" in log


def test_no_downloads_when_podcasts_cannot_be_told_apart(tmp_path: Path):
    # Without the content types a podcast looks like a book: download nothing.
    proc = run_downloader(tmp_path, ["B000000001"], [], {"STUB_API_FAIL": "1"})
    assert proc.returncode != 0
    assert calls(tmp_path) == []


def test_shows_are_skipped_like_podcasts(tmp_path: Path):
    # Audible types some podcast series as Show / Periodical (bd b0my.8):
    # they passed the Podcast-only filter and sat in the retry state.
    var = tmp_path / "var"
    var.mkdir()
    (var / "audiobook-download-retry.tsv").write_text("S000000009\t2\t1\tLicenseDenied\n")
    library = ["B000000001", "S000000001", "S000000009"]
    proc = run_downloader(tmp_path, library, [], {"STUB_SHOWS": "S000000001 S000000009"})
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert calls(tmp_path) == ["B000000001"]
    assert "S000000009" not in (var / "audiobook-download-retry.tsv").read_text()
    log = (tmp_path / "data" / "logs" / "audiobook_downloader.log").read_text()
    assert "Podcasts and shows skipped: 2" in log


def test_installation_exclude_list_is_never_downloaded(tmp_path: Path):
    # Titles the operator deleted on purpose stay deleted (bd b0my.8): the
    # installation lists them, one ASIN per line, comments and junk ignored.
    var = tmp_path / "var"
    var.mkdir()
    (var / "audiobook-download-retry.tsv").write_text("B000000009\t2\t1\tLicenseDenied\n")
    exclude = tmp_path / "exclude.txt"
    exclude.write_text("# deleted 2026-12-07\nB000000002  West Cork\n\nB000000009\r\nnot-an-asin\n")
    library = ["B000000001", "B000000002", "B000000009"]
    env = {"AUDIOBOOKS_DOWNLOAD_EXCLUDE": str(exclude)}
    proc = run_downloader(tmp_path, library, [], env)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert calls(tmp_path) == ["B000000001"]
    assert "B000000009" not in (var / "audiobook-download-retry.tsv").read_text()
    log = (tmp_path / "data" / "logs" / "audiobook_downloader.log").read_text()
    assert "Excluded by the installation's list: 2" in log


def test_missing_exclude_list_excludes_nothing(tmp_path: Path):
    env = {"AUDIOBOOKS_DOWNLOAD_EXCLUDE": str(tmp_path / "absent.txt")}
    proc = run_downloader(tmp_path, ["B000000001", "B000000002"], [], env)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert sorted(calls(tmp_path)) == ["B000000001", "B000000002"]
