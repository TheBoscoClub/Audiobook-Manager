#!/usr/bin/env python3
# /test:wiring-exception: standalone CLI tool, not service-graph wired. Operator runs manually as needed (also exposed via audiobook-embed-covers wrapper).
"""
Embed cover art into Opus audiobook files using mutagen.

This script finds all .opus files in the Library directory and embeds
the corresponding cover image using METADATA_BLOCK_PICTURE Vorbis comments.

File discovery goes through ``scanner.utils.canonical.iter_library_files``
(Audiobook-Manager-fud) rather than a bare ``rglob``, but with both
canonicality exclusions disabled — this tool processes every opus under the
directory it is given, ``translated/`` chapter artifacts included. Those
artifacts almost never have a sibling image, so they are reported as
"no cover found" and skipped; the cost is scan time, not wrong output.

Usage:
    python3 embed-cover-art.py [--dry-run] [--parallel N]

Paths come from library/config.py (environment, then audiobooks.conf):
    AUDIOBOOKS_LIBRARY - Path to audiobook library directory
    AUDIOBOOKS_LOGS    - Path to log directory
"""

import argparse
import base64
import os
import pwd
import sys
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
from typing import Optional, Tuple

try:
    from mutagen.flac import Picture
    from mutagen.oggopus import OggOpus
except ImportError:
    # The installed command links here with the system python3; mutagen lives
    # in the app's venv beside this script (<app>/library/venv). Run there once
    # (bd Audiobook-Manager-b0my.11).
    _venv_py = Path(__file__).resolve().parents[1] / "library" / "venv" / "bin" / "python"
    if _venv_py.is_file() and not os.environ.get("_EMBED_COVERS_REEXEC"):
        os.environ["_EMBED_COVERS_REEXEC"] = "1"
        # B606: a fixed interpreter path beside this script, no shell
        os.execv(str(_venv_py), [str(_venv_py), str(Path(__file__).resolve()), *sys.argv[1:]])  # nosec B606
    print("Error: mutagen is required. Install with: pip3 install mutagen")
    sys.exit(1)


def _require_audiobooks_user() -> None:
    """Abort if not running as the audiobooks user (mirrors lib/audiobook-config.sh)."""
    if os.environ.get("AUDIOBOOKS_SKIP_USER_GATE") == "1":
        return
    current = pwd.getpwuid(os.getuid()).pw_name
    if current == "audiobooks":
        return
    script_name = os.path.basename(sys.argv[0]) if sys.argv else "<script>"
    rest_args = " ".join(sys.argv[1:]) if len(sys.argv) > 1 else ""
    print(
        f"error: {script_name} must run as the audiobooks user.\n"
        f"  current:  {current} (uid {os.getuid()})\n"
        f"  required: audiobooks\n"
        f"\n"
        f"Re-invoke with: sudo -u audiobooks {script_name} {rest_args}",
        file=sys.stderr,
    )
    sys.exit(1)


# The scanner package lives beside this script in both layouts: the project
# tree (<project>/scripts + <project>/library) and the installed app
# (<install>/scripts + <install>/library, per install.sh's wrapper, which
# execs <install>/library/venv/bin/python <install>/scripts/...). Same
# sys.path idiom as scripts/email-report.py.
_LIB_DIR = Path(__file__).resolve().parent.parent / "library"
if _LIB_DIR.is_dir() and str(_LIB_DIR) not in sys.path:
    sys.path.insert(0, str(_LIB_DIR))

# noqa on the import: it must follow the sys.path insert above.
from scanner.utils.canonical import iter_library_files  # noqa: E402

# Paths as the rest of the app reads them: environment, then the installation's
# audiobooks.conf, then built-in defaults (bd Audiobook-Manager-b0my.11).
from config import AUDIOBOOKS_LIBRARY, AUDIOBOOKS_LOGS  # noqa: E402

LIBRARY_DIR = str(AUDIOBOOKS_LIBRARY)
LOG_DIR = str(AUDIOBOOKS_LOGS)
LOG_FILE = os.path.join(LOG_DIR, "embed_cover_art.log")


def find_cover_image(opus_path: Path) -> Optional[Path]:
    """Find a cover image in the same directory as the opus file."""
    directory = opus_path.parent
    opus_stem = opus_path.stem

    # Try exact match first (same name as opus file)
    for ext in [".jpg", ".jpeg", ".png"]:
        cover_path = directory / f"{opus_stem}{ext}"
        if cover_path.exists():
            return cover_path

    # Try common cover names
    for name in ["cover", "Cover", "folder", "Folder"]:
        for ext in [".jpg", ".jpeg", ".png"]:
            cover_path = directory / f"{name}{ext}"
            if cover_path.exists():
                return cover_path

    # Find any image file in directory
    for ext in ["*.jpg", "*.jpeg", "*.png"]:
        images = list(directory.glob(ext))
        if images:
            return images[0]

    return None


def has_embedded_cover(opus_path: Path) -> bool:
    """Check if opus file already has embedded cover art."""
    try:
        audio = OggOpus(str(opus_path))
        return "metadata_block_picture" in (audio.tags or {})
    except Exception:
        return False


def get_mime_type(cover_path: Path) -> str:
    """Determine MIME type from file extension."""
    ext = cover_path.suffix.lower()
    if ext in [".jpg", ".jpeg"]:
        return "image/jpeg"
    elif ext == ".png":
        return "image/png"
    else:
        return "image/jpeg"  # Default to JPEG


def embed_cover(opus_path: Path, cover_path: Path, dry_run: bool = False) -> Tuple[bool, str]:
    """
    Embed cover art into opus file using mutagen.

    Returns:
        Tuple of (success: bool, message: str)
    """
    if dry_run:
        return True, f"DRY RUN: Would embed {cover_path.name} into {opus_path.name}"

    try:
        # Load opus file
        audio = OggOpus(str(opus_path))

        # Create Picture object
        picture = Picture()
        picture.type = 3  # Front cover
        picture.mime = get_mime_type(cover_path)
        picture.desc = "Front cover"

        # Read image data
        with open(cover_path, "rb") as f:
            picture.data = f.read()

        # Encode to base64 for Vorbis comment
        picture_data = picture.write()
        encoded_data = base64.b64encode(picture_data).decode("ascii")

        # Add to tags
        audio["metadata_block_picture"] = [encoded_data]
        audio.save()

        return True, f"Embedded {cover_path.name} ({len(picture.data)} bytes)"

    except Exception as e:
        return False, f"Error: {str(e)}"


def process_file(opus_path: Path, dry_run: bool = False) -> Tuple[str, bool, str]:
    """Process a single opus file."""
    # Skip if already has cover
    if has_embedded_cover(opus_path):
        return str(opus_path), True, "Already has embedded cover"

    # Find cover image
    cover_path = find_cover_image(opus_path)
    if cover_path is None:
        return str(opus_path), False, "No cover image found"

    # Embed cover
    success, message = embed_cover(opus_path, cover_path, dry_run)
    return str(opus_path), success, message


def main():
    _require_audiobooks_user()

    parser = argparse.ArgumentParser(description="Embed cover art into Opus audiobook files")
    parser.add_argument(
        "--dry-run", action="store_true", help="Show what would be done without making changes"
    )
    parser.add_argument(
        "--parallel", type=int, default=8, help="Number of parallel workers (default: 8)"
    )
    parser.add_argument(
        "--limit", type=int, default=0, help="Limit number of files to process (0 = no limit)"
    )
    parser.add_argument(
        "--dir",
        type=str,
        default=LIBRARY_DIR,
        help=f"Directory to process (default: {LIBRARY_DIR})",
    )
    args = parser.parse_args()

    library_dir = Path(args.dir)
    if not library_dir.exists():
        print(f"Error: Directory not found: {library_dir}")
        sys.exit(1)

    # Find all opus files. Walked via the canonical library iterator
    # (Audiobook-Manager-fud). Both canonicality exclusions are switched OFF
    # deliberately, preserving this tool's historical reach: it embeds art
    # into every opus it is pointed at, including `translated/` per-chapter
    # artifacts, and `--dir` may name a subtree that is not a library root at
    # all. See the note in the module docstring.
    print(f"Scanning {library_dir} for opus files...")
    opus_files = list(
        iter_library_files(
            library_dir,
            ("*.opus",),
            exclude_cover_art=False,
            exclude_translated=False,
        )
    )

    if args.limit > 0:
        opus_files = opus_files[: args.limit]

    total = len(opus_files)
    print(f"Found {total} opus files")

    if args.dry_run:
        print("DRY RUN MODE - no changes will be made")

    print(f"Processing with {args.parallel} parallel workers...")
    print()

    # Track results
    success_count = 0
    skip_count = 0
    fail_count = 0
    failed_files = []

    # Process files in parallel
    with ThreadPoolExecutor(max_workers=args.parallel) as executor:
        futures = {
            executor.submit(process_file, opus_path, args.dry_run): opus_path
            for opus_path in opus_files
        }

        for i, future in enumerate(as_completed(futures), 1):
            opus_path = futures[future]
            try:
                path, success, message = future.result()

                if success:
                    if "Already" in message or "DRY RUN" in message:
                        skip_count += 1
                        status = "SKIP"
                    else:
                        success_count += 1
                        status = "OK"
                else:
                    fail_count += 1
                    status = "FAIL"
                    failed_files.append((path, message))

                # Progress output
                filename = Path(path).name
                if len(filename) > 50:
                    filename = filename[:47] + "..."
                print(f"[{i}/{total}] {status}: {filename} - {message}")

            except Exception as e:
                fail_count += 1
                failed_files.append((str(opus_path), str(e)))
                print(f"[{i}/{total}] FAIL: {opus_path.name} - {e}")

    # Summary
    print()
    print("=" * 60)
    print("SUMMARY")
    print("=" * 60)
    print(f"Total files:     {total}")
    print(f"Embedded:        {success_count}")
    print(f"Skipped:         {skip_count}")
    print(f"Failed:          {fail_count}")

    if failed_files:
        print()
        print("Failed files:")
        for path, message in failed_files[:20]:
            print(f"  {Path(path).name}: {message}")
        if len(failed_files) > 20:
            print(f"  ... and {len(failed_files) - 20} more")

    # Log results
    log_dir = Path(LOG_DIR)
    log_dir.mkdir(parents=True, exist_ok=True)

    with open(LOG_FILE, "a") as f:
        from datetime import datetime

        f.write(f"\n{'=' * 60}\n")
        f.write(f"Run: {datetime.now().isoformat()}\n")
        f.write(
            f"Total: {total}, Embedded: {success_count},"
            f" Skipped: {skip_count}, Failed: {fail_count}\n"
        )
        if failed_files:
            f.write("Failed files:\n")
            for path, message in failed_files:
                f.write(f"  {path}: {message}\n")


if __name__ == "__main__":
    main()
