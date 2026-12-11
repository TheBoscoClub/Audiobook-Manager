"""Queue rebuild: the title fallback must not rescan the library per source.

bd Audiobook-Manager-bd38.7. A source whose ASIN is not in the converted index
used to walk the converted titles line by line in bash, building a word
signature (a pipeline of five processes) per title per source: about 22 s per
source on a real library, over an hour for 160 unconverted episodes. The
builder now builds the signature index once per rebuild and looks titles up in
it. Two proofs, both on synthetic libraries in temp directories:

* equivalence: the queue equals an independent model of the matching rules
  (exact, prefix both ways with a word boundary, main title, word set), so no
  false match was added or lost;
* cost: the number of ``sort`` processes a rebuild starts stays near the
  number of sources, instead of sources times library titles.
"""

from __future__ import annotations

import os
import random
import shutil
import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

REPO = Path(__file__).resolve().parents[2]
BUILDER = Path(
    os.environ.get("QUEUE_BUILDER_UNDER_TEST", REPO / "scripts" / "build-conversion-queue")
)

WORDS = (
    "harbour lantern quiet distant river stone winter garden ember orchard "
    "signal glass anchor meadow falcon ledger compass velvet thunder paper "
    "marble sparrow copper violet saddle cinder willow beacon fable gravel "
    "juniper tundra mosaic quarry bramble lagoon pepper ridge salmon talon"
).split()


def run_builder(
    tmp_path: Path, sources: list[str], library_titles: list[str], count_sort: bool = False
) -> tuple[list[str], int]:
    src = tmp_path / "Sources"
    lib = tmp_path / "Library"
    data = tmp_path / "data"
    for d in (src, lib, data / ".index", tmp_path / "staging", tmp_path / "home"):
        d.mkdir(parents=True, exist_ok=True)
    for name in sources:
        (src / name).write_bytes(b"\0" * 512)
    for i, title in enumerate(library_titles):
        book = lib / "Some Author" / f"book{i}"
        book.mkdir(parents=True)
        (book / f"{title}.opus").write_bytes(b"\0" * 512)
    path = os.environ["PATH"]
    counter = tmp_path / "sort-calls.log"
    if count_sort:
        # A pass-through counter: it records each start, then runs the real sort
        # by absolute path (it never calls its own name).
        real_sort = shutil.which("sort")
        assert real_sort
        wrapper_dir = tmp_path / "wrap"
        wrapper_dir.mkdir()
        wrapper = wrapper_dir / "sort"
        wrapper.write_text(f'#!/bin/bash\necho x >>"{counter}"\nexec {real_sort} "$@"\n')
        wrapper.chmod(0o755)
        path = f"{wrapper_dir}:{path}"
    env = {
        "PATH": path,
        "HOME": str(tmp_path / "home"),
        "AUDIOBOOKS_DATA": str(data),
        "AUDIOBOOKS_SOURCES": str(src),
        "AUDIOBOOKS_LIBRARY": str(lib),
        "AUDIOBOOKS_STAGING": str(tmp_path / "staging"),
        "AUDIOBOOKS_DATABASE": str(tmp_path / "absent.db"),
        "AUDIOBOOKS_VAR_DIR": str(tmp_path / "var"),
        "AUDIOBOOKS_LOGS": str(tmp_path / "logs"),
    }
    proc = subprocess.run(
        ["bash", str(BUILDER), "--rebuild"], env=env, capture_output=True, text=True, timeout=600
    )
    assert proc.returncode == 0, proc.stderr
    queue = data / ".index" / "queue.txt"
    queued = sorted(Path(line).name for line in queue.read_text().splitlines() if line)
    calls = len(counter.read_text().splitlines()) if counter.exists() else 0
    return queued, calls


def norm(title: str) -> str:
    """The builder's normalisation, for the lowercase ASCII titles used here."""
    t = title.replace(":", "").replace("-", " ").replace("_", " ")
    return " ".join(t.lower().split())


def model_converted(source_title: str, library: list[str]) -> bool:
    """Independent model of the ASIN-fallback title rules."""
    s = norm(source_title)
    conv = [norm(t) for t in library]
    mains = []
    for t in library:
        main = t.split(":")[0].split(" - ")[0]
        n = norm(main)
        if " " in n:
            mains.append(n)
    if s in conv:
        return True
    if any(c.startswith(s + " ") for c in conv):
        return True
    if any(s.startswith(c + " ") for c in conv):
        return True
    if any(s == m or s.startswith(m + " ") for m in mains):
        return True
    sig = sorted(s.split(" "))
    return any(sorted(c.split(" ")) == sig for c in conv)


def synthetic_library(seed: int) -> tuple[list[str], list[tuple[str, str]]]:
    """(library titles, [(source filename, source title)]) with every rule exercised."""
    rng = random.Random(seed)
    library: list[str] = []
    for _ in range(60):
        n = rng.randint(1, 4)
        base = " ".join(rng.sample(WORDS, n))
        library.append(base.title() + (": Part Two" if n >= 2 and rng.random() < 0.3 else ""))
    library = sorted(set(library))
    sources: list[tuple[str, str]] = []
    for i in range(150):
        pick = rng.choice(library)
        words = norm(pick).split()
        kind = i % 7
        if kind == 0:  # same book, words reordered
            rng.shuffle(words)
        elif kind == 1:  # same book plus a subtitle
            words = words + ["book", "two"]
        elif kind == 2:  # shorter than a converted title
            words = words[: max(1, len(words) - 1)]
        elif kind == 3:  # a different book sharing two leading words
            words = words[:2] + [rng.choice(WORDS) + "x"]
        elif kind == 4:  # a plural of the last word: a word boundary, not a prefix
            words = words[:-1] + [words[-1] + "s"]
        else:  # unrelated (kinds 5 and 6)
            words = rng.sample(WORDS, rng.randint(1, 4))
        title = " ".join(words)
        asin = f"B0SYN{i:05d}"
        sources.append((f"{asin}_{title.replace(' ', '_')}-AAX_44_128.aaxc", title))
    return library, sources


@pytest.mark.parametrize("seed", [1, 2, 3])
def test_queue_matches_the_rules_model(tmp_path, seed):
    library, sources = synthetic_library(seed)
    expected = sorted(name for name, title in sources if not model_converted(title, library))
    # The synthetic set must exercise both outcomes, or the equality proves nothing.
    assert 10 < len(expected) < len(sources) - 10
    queued, _ = run_builder(tmp_path, [n for n, _ in sources], library)
    assert queued == expected


def test_rebuild_does_not_rescan_library_per_source(tmp_path):
    library, sources = synthetic_library(7)
    unconverted = [
        (n, t) for n, t in sources if not model_converted(t, library)
    ]  # these reach the word-set rule
    assert len(unconverted) >= 20
    _, calls = run_builder(tmp_path, [n for n, _ in sources], library, count_sort=True)
    # One sort per source at most for its own word set, plus a fixed handful for
    # the indexes; the old loop started one per library title per source.
    assert calls < len(sources) + 40, f"{calls} sort processes for {len(sources)} sources"


@pytest.mark.parametrize("words", ["9 10 2a", "2a 10 9", "10 2a 9", "01 1 x", "1 01 x"])
def test_word_signature_ignores_word_order_with_numbers(words):
    # Review of bd38.7: awk compared numeric-looking words as numbers, so the
    # signature depended on the input order when numbers and words interleave.
    script = (REPO / "scripts" / "build-conversion-queue").read_text()
    awk_fn = script.split("AWK_WORD_SIG='", 1)[1].split("'\n", 1)[0]
    out = subprocess.run(
        ["awk", awk_fn + "\n{ print sig($0) }"],
        input=words + "\n",
        capture_output=True,
        text=True,
        check=True,
    ).stdout.strip()
    assert out == " ".join(sorted(words.split(" ")))
