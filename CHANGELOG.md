# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **Build stamp: an install records the commit it came from** — `install.sh` and `upgrade.sh` write
  `BUILD_INFO` (commit, modified flag, build time) next to `VERSION`; `/api/system/version` reports it as `build`
  and the Utilities page shows it; `upgrade.sh --check` offers the same version at a different commit as an
  upgrade instead of "identical"; `--remote` deploys, release tarballs and Docker images carry the stamp
  (bd `Audiobook-Manager-51b`)
- **Browser rescue route for books the Audible API refuses** — when both API formats fail, the downloader fetches the
  book through a signed-in Chromium profile, one at a time, as `<ASIN>_<Title>-LC_128_44100_stereo.aax`, which the
  queue builder and converter already read like an API download (bd `Audiobook-Manager-b0my.9`)
  - Off until `AUDIOBOOKS_BROWSER_PROFILE` names a profile the operator signed in by hand; the route holds no
    credentials and never signs in
  - A sign-in, verification or unknown page stops the route and writes
    `${AUDIOBOOKS_VAR_DIR}/audible-browser.signin-needed`; nothing retries until the operator signs in again and
    deletes it
  - A book Audible itself refuses (`AUDIBLE_KINDLE_DOWNLOAD_ERROR`) stays on the retry list with that reason
  - Playwright joins audible-cli in the isolated acquisition venv, now declared in `library/requirements-audible.txt`
    and used by `install.sh` and `upgrade.sh`; it drives the system Chromium (`AUDIOBOOKS_BROWSER_CHROMIUM`)
- **`audiobook-maintenance`: maintenance from the command line** — a root script on the same host can ask who is
  connected, warn every user and schedule downtime, with no browser and no account
  - `status` prints who is connected and in which state; exit `0` nobody (or the app is not running), `10` connected
    but nobody listening, `20` someone listening, anything else unknown — only `0` means nobody, and "not running" is
    claimed only when the API unit is inactive or failed and its port refuses connections
  - `announce "<text>"` and `clear [ID]` post and remove the banner; `window add --start --minutes --lead-hours
    --message` and `window cancel ID` schedule a host-downtime window; `clear` and `cancel` touch only what this
    command created
  - New API paths under `/api/local/maintenance/`, opened by a token the API writes to
    `AUDIOBOOKS_MAINTENANCE_TOKEN_FILE` (default `${AUDIOBOOKS_RUN_DIR}/maintenance-token`, `0400`) at every start;
    refused for any non-loopback peer and for anything relayed by the reverse proxy, which itself answers 404 for
    `/api/local/`
  - Root steps down to the `audiobooks` user before any application code runs (bd `Audiobook-Manager-bd38.1`)
- **`host_downtime` maintenance task**: a window type that announces at its lead time and runs no job, also
  selectable in the Maint Sched tab (bd `Audiobook-Manager-bd38.1`)
- **Download exclude list** — ASINs in `AUDIOBOOKS_DOWNLOAD_EXCLUDE` (default
  `${AUDIOBOOKS_VAR_DIR}/audiobook-download-exclude.txt`, one per line, `#` comments) are never downloaded and leave
  the retry state; the downloader only sees files on disk, so a title deleted on purpose otherwise comes back on the
  next run (bd `Audiobook-Manager-b0my.8`)
- **A polling browser reports its player and rejoins by itself**: each fallback poll carries `?state=` and is
  counted as `browsing`, `connected` or `listening`; every poll tick also retries the WebSocket, so a tab that was
  open across an API restart no longer polls forever and holds `audiobook-maintenance status` at `20`
  (bd `Audiobook-Manager-bd38.4`)
- **Browsers that fell back to polling are counted as connected**: a logged-in session that polled
  `/api/maintenance/announcements` within the last 60 seconds is reported with state `polling` by the local status
  (bd `Audiobook-Manager-bd38.1`)
- **Installation-value guard covers commit messages and pushes**: the map loading and matching move to
  `scripts/hooks/lib/installation-values.sh`, shared by `pre-commit` (messages and behaviour unchanged) and two new
  tracked hooks
  - `scripts/hooks/commit-msg` judges the message after the promotional-trailer scrubber (the one copy stays
    `.beads/hooks/commit-msg`, called when present); git's comment lines and the `-v` diff below the cut line are not
    judged, following `core.commentChar`/`core.commentString` and `commit.cleanup`
  - `scripts/hooks/pre-push` judges every pushed commit's message, the paths it adds or renames to and its added
    lines, so cherry-picks, rebases, `am`, merges and `--no-verify` commits are caught; only the destination's own
    tracking refs count as already published; deletions are skipped; names the commit and file, never the value
  - `scripts/install-hooks.sh` installs all three, keeps every `LIVE-SYNC` and `BEADS INTEGRATION` block, and stays
    idempotent; same fail-closed rules as `pre-commit` (bd `Audiobook-Manager-emu`)
- **Installation-value guard in `scripts/hooks/pre-commit`**: `check_installation_values` refuses any staged added line
  or staged path — every file, comments included, empty new files and renames too — containing a key of the gitignored
  `.claude/local-scrub-map.txt` (`key==>replacement`, literal, `literal:` or `regex:`, the format
  `git filter-repo --replace-text` reads; literal keys match case-insensitively; BOM, CR and surrounding whitespace
  stripped)
  - A linked worktree uses the main checkout's map (it has no copy of the gitignored file); no map anywhere means
    nothing to check
  - Fails closed on a map that is unreadable, not a regular file, holds no keys, has a bad regex or a `glob:` key;
    diff prefixes are pinned so `diff.noprefix`/`diff.mnemonicPrefix` cannot shift its labels
  - 30 new cases in `library/tests/test_pre_commit_hook.py`, 25 red against the previous hook; each defence also
    killed by its own mutant (10 mutants, 0 survivors) (bd `Audiobook-Manager-52o`)

### Changed

- **Downloads no longer use the Audible API** — Audible ended API downloads, so the library list and every book now come
  through the signed-in browser profile (bd `Audiobook-Manager-bb90.5`)
  - `audible-browser-download.py --list` reads the whole library from audible.com, or fails; never a partial list
  - `audiobook-downloader.timer` runs daily at 04:30 instead of every 5 minutes; without `AUDIOBOOKS_BROWSER_PROFILE`
    downloads are off
  - Signed out, or library unreadable: the operator is mailed once (`ADMIN_EMAIL`, else `SMTP_FROM`) and downloads
    resume by themselves; the `audible-browser.signin-needed` latch is gone
  - A sign-in page is tried three times, 10 minutes apart (`AUDIOBOOKS_BROWSER_RETRY_WAIT`), before it counts as signed
    out: Amazon can show one briefly to a live session
  - A failed library fetch can no longer reuse the previous run's list
- **The downloader no longer downloads podcasts**: `download-new-audiobooks` reads each library item's
  `content_type` and `content_delivery_type` from the library API (`audible api 1.0/library`) and drops every
  `Podcast` / `PodcastEpisode` / `PodcastParent` ASIN before choosing what to fetch; episodes carry a runtime, so the
  old empty-runtime filter let them through, and their retry-state entries now drop out too
  - The log gains `Podcasts skipped: N`
  - If the content types cannot be fetched or read, the run downloads nothing and exits 1 — without them a podcast
    looks like a book
- **Unit files install to `/usr/local/lib/systemd/system`**: a system install keeps its 23 `audiobook*` unit files in
  the directory systemd searches for administrator-installed units; `/etc/systemd/system` keeps only what belongs to
  the administrator — drop-ins (`<unit>.d/`) and the links `systemctl enable` writes — so a host can version the unit
  directory as one flat directory (bd `Audiobook-Manager-b0my.1`)
  - `upgrade.sh` moves an existing install one unit at a time — disable while the old file still backs the unit,
    remove it, `daemon-reload`, enable again only if it was `enabled` — and does so on every upgrade, because a
    regular file left in `/etc/systemd/system` shadows the new copy; a symlink there (a mask, the administrator's
    own link) is left alone; disabled, static and operator-disabled units come out as they went in
  - `_unit_file_path` is the one lookup for an installed unit (unit directory, else the legacy one); the orphan
    audit scans both directories
  - `install.sh` creates the directory once (`0755 root:root`, both levels named) and retires legacy copies when run
    over an older deployment; `uninstall.sh` removes only `audiobook*` unit files there and the directory only when
    that leaves it empty
  - `scripts/reconcile-filesystem.sh` (new optional `UNIT_DIR`) and `validate_release_requirements` (new fifth
    argument) accept a unit in either directory, so an upgrade engine from before the move still passes the gate
  - User installs (`~/.config/systemd/user`) are unchanged

- **Cloudflare purge after an upgrade reads the installation's own configuration**: `upgrade.sh`
  `purge_cloudflare_cache` takes `CF_ZONE_ID` and `CLOUDFLARE_PURGE_TOKEN` or `CLOUDFLARE_PURGE_TOKEN_FILE` from the
  environment or `/etc/audiobooks/audiobooks.conf` — the keys `/api/system/purge-cache` already reads — instead of a
  credential store in the invoking user's home directory; unset means skipped, and an unreadable config is reported
  as unreadable rather than as unset; `KEY = value` spacing is read as the API reads it; documented in
  `etc/audiobooks.conf.example`, `docs/ARCHITECTURE.md`, `docs/MULTI-LANGUAGE-SETUP.md` and `docs/SERVERLESS-OPS.md`
  (bd `Audiobook-Manager-6lv`)
  - A CLI upgrade by a user who cannot read the config or the token file reads them through `sudo -n` — the
    sudo the upgrade already holds, never prompting or waiting — and purges like a web-UI upgrade; only the key
    lines leave the config (privileged `grep`, never sourced), the token reaches `curl` on stdin only; a refused or
    failed privileged read is reported as unreadable, never as an unset key (bd `Audiobook-Manager-obtt`; an
    environment `CLOUDFLARE_PURGE_TOKEN_FILE` fallback without a note: bd `Audiobook-Manager-3q1e`)
- **`scripts/gpu-node.sh` and `scripts/gpu-budget-guard.sh` take the Vast.ai key only as given**: `VAST_API_KEY` or
  `VAST_API_KEY_FILE`; neither set is an error — the fallback to a personal secret-injection tool is gone (the
  services already get `VAST_API_KEY_FILE` from their `derive-secrets` drop-ins) (bd `Audiobook-Manager-6lv`)
- **iOS repro diagnostics need their account names from the environment**: `.claude/diagnostics/playwright_ios_repro.py`
  and `browserstack_ios_repro.py` read the QA login from `AUDIOBOOKS_QA_USER` and the BrowserStack credentials file
  from `BROWSERSTACK_CREDENTIALS_FILE`, with no defaults (checked after `--help`); the secrets-file header is matched
  by whole words; the QA app module builds its login body with `jq` (bd `Audiobook-Manager-7o9`)
- **VM roles, not VM names, in tracked files**: rules, reference docs, plans, `CHANGELOG.md` and a test docstring name
  the test, QA and dev VMs by role (`<test-vm-name>`, `<qa-vm-name>`, `<dev-vm-name>`) and the `/test` VM map by
  description; this host's names live in gitignored `.claude/rules/local-vms.md` (bd `Audiobook-Manager-bl9`)
- **QA VM lifecycle decided**: Claude never leaves the QA VM running; the operator may — `.claude/rules/testing.md` QA
  row and `.claude/rules/vm-lifecycle.md`; the QA modules (`test-audiobook-manager-qa-app.md`, `-qa-docker.md`)
  bring the VM up with `vm-session up` instead of a bare `virsh start` and shut it down with `vm-session down`
  (a no-op on an operator-started VM) instead of "Do NOT shut down the QA VM"; `-qa-all.md` shuts it down once, after
  its last phase (bd `Audiobook-Manager-8vw`)
- **About-page creation credit is intentional**: `.claude/rules/testing.md` records it as the one exception to the
  AI-attribution scans (Phase 5c, Phase 8, QA Step 6h); commits and every other file stay unattributed; the
  maintainer's login key in the guard map is now case-sensitive, so login-shaped uses are refused and the capitalised
  author credit passes (bd `Audiobook-Manager-0fh2`)
- **One-off integration runs use the test VM**: `.claude/rules/testing.md` required integration, API, UI, auth and
  E2E tests to run on the test VM yet reserved that VM for `/test` audits alone, leaving a fix outside `/test` no place
  to prove itself; the test VM now serves `/test` and one-off runs (`vm-session up`/`down`, never during an audit; the
  next `/test` reverts it to pristine anyway), and `.claude/rules/vm-lifecycle.md` says the same
  (bd `Audiobook-Manager-x874`)
- **`docs/STORAGE-CAPACITY.md` is a generic guide**: what grows, how to measure it, what is safe to reclaim, with
  `${AUDIOBOOKS_VAR_DIR}`/`${AUDIOBOOKS_HOME}` paths and a per-book measuring command; the dated survey of one host
  moved to a gitignored `docs/local-*.md`; its `ls | xargs rm` backup cleanup became review-then-delete-by-path, and a
  growth figure that contradicted the survey's own numbers is replaced by the measuring method (bd `Audiobook-Manager-52o`)
- **Markdown lint is a CI gate**: `.github/workflows/ci.yml` runs markdownlint-cli 0.48.0 (pinned, same as local) over
  the file list from `git ls-files -- '*.md'`, dot-directories included (`.beads/` excluded via `.markdownlintignore`),
  and fails on an empty list — a `'**/*.md'` glob skipped `.claude/` and markdownlint exits 0 when given nothing to lint;
  the config is now tracked (`.gitignore` no longer ignores `.markdownlint.*` or `.markdownlintignore`) —
  `.markdownlint.json` is the one config, `.markdownlint-cli2.jsonc` (unread by markdownlint-cli) removed with its extra
  ignores folded into `.markdownlintignore`; checkout sets `persist-credentials: false` (bd `Audiobook-Manager-4no`)
- **Always-loaded rules trimmed**: narrative, incidents and mechanism moved verbatim from `CLAUDE.md` and
  `.claude/rules/*.md` into `.claude/docs/rules-reference/` (not auto-loaded) — loaded size 18,631 → 15,897 chars, every
  binding rule kept (lossless check: each removed line found whole in a reference doc; independent binding-semantics
  review, 0 clauses unloaded)

### Removed

- **Unused `--vm` fixtures in `library/tests/conftest.py`**: `ensure_vm_running` and `deploy_to_vm` had no consumer
  (no test requested either) — revived, they would have started the VM with a bare `virsh start`, never shut it down,
  and probed SSH with `StrictHostKeyChecking=no`; the `--vm` files collect the same 94 tests without them; their
  `.vulture_whitelist.py` entries and a stale `SKIP_VM_DEPLOY` note in `test_auth_integration.py` went with them
  (bd `Audiobook-Manager-vss9`)

### Fixed

- **The duplicate-removal scripts delete a book's dependent rows too** — `find_duplicates.py` and
  `cleanup_audiobook_duplicates.py` opened the database with foreign keys off, so a removed book left its
  subtitle, translation and streaming rows behind; both now open it with `PRAGMA foreign_keys=ON`, and the
  schema's cascades run (bd `Audiobook-Manager-3ymd`)
- **The uninstaller lists the upgrade backups it leaves behind** — `<install dir>.backup.<date>` directories survive
  every uninstall, `--delete-data` included, and the orphan scan reported *Clean* because it never looked for them; it
  now lists each one and says how to remove it, and `--help` says they are kept (bd `Audiobook-Manager-b0my.4`)
- **A fresh install enables its core services** — `install.sh` named `audiobook-api`, `-proxy`, `-redirect`,
  `-converter`, `-mover` and `-scheduler` without `.service`, so its enable step found no such unit file and skipped
  them silently; they ran only because `audiobook.target` pulled them in. The names are complete and the step
  treats a bare name as a `.service` (bd `Audiobook-Manager-b0my.3`)
- **A fresh install no longer fails its own check while the services are still starting** — the smoke probe waits
  up to `SMOKE_HEALTH_WAIT_SECS` seconds (default 60) for `/api/system/health` instead of asking once, and the
  release gate and the probe's schema check wait `SQLITE_BUSY_TIMEOUT_MS` (default 15000) for a database lock and
  report a database they cannot read as unreadable instead of listing its columns and tables as missing
  (bd `Audiobook-Manager-b0my.2`). The cause seen on a fresh test install: `install.sh` started the services before
  normalizing the tree's permissions, so the API failed to enter its working directory, hit its start limit and
  stayed failed; permissions are now normalized first, as `upgrade.sh` already did
- **Reimporting the database keeps every book's id** — `import_to_db.py` (the Utilities page's *Reimport* and
  `audiobook-import`) deleted every book and re-inserted it under a new id, cutting it off from its subtitles,
  translations, sampler and streaming rows and from users' positions and history in the auth database; it now
  re-inserts each book under the id its `file_path` had, and a new book still gets a never-used id
  (bd `Audiobook-Manager-kyvs.1`)
- **An outage no longer shows the upgrade page because of a leftover status file** — the reconciler at the end of
  every install and upgrade removes `<caddy dir>/upgrade-status.json` when it is the helper's file, older than
  `CADDY_STATUS_STALE_MIN` minutes (default 60) and no `audiobook-upgrade-helper` is running; helpers before 8.7.1
  left it behind, and Caddy reads its presence as an upgrade in progress (bd `Audiobook-Manager-42i`)
- **QA module 6c no longer puts the TOTP secret on a command line** — the step used the whole multi-environment secrets
  file as one secret and interpolated it into a `python3 -c` argument, visible in the process list; the new
  `.claude/diagnostics/qa_totp_code.py` picks only the block whose header names QA, TOTP and `$AUDIOBOOKS_QA_USER` as
  whole words and keeps the secret inside its own process (bd `Audiobook-Manager-civ6`)
- **The queue rebuild no longer takes an hour** — the title fallback for a source whose ASIN is not converted walked
  every converted title in bash, signing each word set with a five-process pipeline, about 22 s per source; the
  builder now signs the converted titles once per run (`converted_sig.idx`) and looks each source up with one `awk`
  and one `grep`, and the prefix rules run in one `awk` each; the matching rules and their word boundaries are
  unchanged (bd `Audiobook-Manager-bd38.7`)

- **`AAXtoMP3 --no-clobber` skips an existing book instead of aborting** — the skip path removed an unset
  `tmp_chapter_file` under `nounset`; and `set -e errexit` / `set +e errexit` are now `set -o errexit` /
  `set +o errexit`, so they no longer overwrite the function's positional parameters with the word `errexit` (bd
  `Audiobook-Manager-q8e`)
- **`audiobook-user info` lists every session, newest first** — it printed whichever session the database returned
  first (a months-old one for a user with several); sessions now also record the browser's address and user agent
  instead of the proxy's (`127.0.0.1` / `Python-urllib`): the proxy forwards `User-Agent`, and the address comes
  from the proxy-authored `X-Real-IP`, honoured only for a loopback peer, so a forged header from any other client
  changes nothing (bd `Audiobook-Manager-6mhy`)
- **Duplicate delete keeps the book listed** — a library path whose file is already gone no longer drops its database
  row, and when the identical surviving copy has no row the deleted copy's row is repointed to it; the checksum-index
  appenders in `move-staged-audiobooks` and `download-new-audiobooks` skip an unreadable file instead of indexing it
  under the empty-input MD5 (bd `Audiobook-Manager-8wne`)

- **CDN purge says when it could not read the config** — with `CF_ZONE_ID` and `CLOUDFLARE_PURGE_TOKEN_FILE` in the
  environment and an unreadable `audiobooks.conf`, the purge used the file token without a word although an inline
  token in the config outranks it; it now names the unreadable config; the "no repeated sudo calls after a failed
  read" guarantee has a test (bd `Audiobook-Manager-3q1e`)
- **The API's derive-secrets drop-in carries no host's store entry name** — the template holds a placeholder rendered
  from `CLOUDFLARE_PURGE_TOKEN_STORE_VAR` (environment or `audiobooks.conf`); unset writes nothing and leaves an
  installed drop-in alone, so an existing host keeps working until its config names the entry (bd
  `Audiobook-Manager-1c32`)
- **`install-hooks.sh` no longer rewrites hooks after a beads fixup** — blank lines before the beads block, which
  `beads-fixup.sh` adds on every run, no longer count as a difference: "already installed", no `.backup` copy (bd
  `Audiobook-Manager-9ydf`)
- **The warmth probe now probes the GPU node actually in use** — `gpu_health` checked only the decommissioned RunPod
  account, so it always answered cold and the sampler always fired at its worst-case segment; it now also asks the
  whisper-gpu service at `AUDIOBOOKS_WHISPER_GPU_URL` / `_HOST` (the tunnel to the rented node) and reports warm only
  while that answers (bd `Audiobook-Manager-hu8`)
- **`gpu-node.sh` no longer rents a host too slow to finish loading** — offers below `GPU_NODE_MIN_INET_DOWN` (default
  2000 Mbit/s, `0` disables; `search --min-down` for one search) are skipped, and `GPU_NODE_GPU` is now a preference
  list tried in order (default `A100 SXM4,A100 PCIE,L40S,RTX 6000Ada,H100 SXM`; the old single default, H100 SXM, had
  no offers); the per-run drain cap (`AUDIOBOOKS_DRAIN_BUDGET_USD`, drain, reaper and config library) now defaults to
  25 dollars, so the price ceiling clears typical A100/L40S/H100 rates (bd `Audiobook-Manager-535`)
- **The drain reaper no longer fails every 10 minutes on a host that never uses the drain** — when the derive-secrets
  drop-in pointed at a key file that was never written, the reaper died with "not readable"; it now logs
  "no Vast.ai credential and no drain configured" and exits 0, and the drop-in's `derive-service-secret` step
  tolerates a store without `VAST_API_KEY` (`ExecStartPre=-+`). A host with the drain configured (enabled timer,
  ledger or live marker) still fails closed (bd `Audiobook-Manager-xjr`)
- **Podcast series typed as shows are no longer downloaded** — Audible types some series `Show`, delivered as
  `Periodical`; the podcast filter tested only `Podcast`, so they passed and sat in the retry state (bd
  `Audiobook-Manager-b0my.8`)
- **Translation-drain SIGTERM tests no longer depend on pipe EOF** — they waited for every process holding the drain's
  stdout pipe, not for the drain itself, which timed out once on CI; they now wait on the drain and report the stub
  call log on a timeout (bd `Audiobook-Manager-goa`)
- **`pyright library` reports no errors** — typed `Optional` handling in tests, `__doc__` and the `config.py` path-key
  loop, with no behaviour change (bd `Audiobook-Manager-n2w`)

- **The duplicate finder finishes when a list passes 30 names** — `| head -30` under `pipefail` killed the run with
  SIGPIPE (exit 141) once more than 30 duplicates or same-title files were listed: the dry run failed and `--remove`
  never reached its deletions; the lists are now cut by array slice (bd `Audiobook-Manager-bd38.8`)
- **The source-duplicates API removes when asked** — `{"dry_run": false}` ran the finder without `--remove`, so it
  only ever reported; it now removes the identical copies the finder verifies (only a JSON `false` removes; any other
  value stays a dry run), reports `removed`, and reads its counts from the finder's summary lines instead of any digit
  after "duplicate" (bd `Audiobook-Manager-bd38.8`)
- **The duplicates API never deletes the last copy** — `delete-by-path` deleted whatever paths the client sent; it
  now deletes a file only when another file, listed under the same checksum and not in the request, matches its size
  and first-1 MiB MD5 when read at that moment, and lists the rest as kept; the checksum index skips files it cannot
  read instead of filing them under the checksum of empty input (bd `Audiobook-Manager-bd38.9`)
- **A fresh install ships no dev artifacts** — `install.sh` copied `library/`, `lib/` and `converter/` with `cp -r`,
  so an install from a working checkout shipped the dev venv, dev databases, the dev TLS key in `library/certs`,
  `.claude-*` session files under the served `web-v2/` and coverage output; it now copies with `upgrade.sh`'s
  never-ship list (read from it as data, one canonical copy) and its site excludes, and copies nothing if that list
  is missing (bd `Audiobook-Manager-b0my.13`)
- **Duplicate-source finder removes only identical copies, `.aax` included** — `find-duplicate-sources` (and the
  Utilities page action that runs it) removed a file whose normalised title matched another, so two editions of one
  title lost one; it now removes a file only when its extension, size and first-1 MiB MD5 match the copy kept, and
  `--remove` no longer stops after the first file (bd `Audiobook-Manager-bd38.6`)
- **`.aax` sources are seen everywhere `.aaxc` ones are** — the canonical Sources walk, the regenerated checksum index,
  `fix_opus_metadata.sh`, `audiobook-status`, the corruption report and the current-conversion display
- **A failed copy of an installed file fails the upgrade**: `do_upgrade` runs with errexit off, so a `cp`, `chmod` or
  `rsync` that failed for `scripts/`, `upgrade.sh`/`migrate-api.sh`, `lib/audiobook-config.sh`, `library/`,
  `converter/`, the systemd templates or the unit files went unseen and the upgrade reported complete over stale files;
  each step now goes through `_upgrade_step`, which lists it under `Upgrade incomplete` and fails the run
  (bd `Audiobook-Manager-so9c`)

- **Upgrades no longer ship test and coverage output into `library/`**: `.mypy_cache/`, `.benchmarks/`, `htmlcov/`,
  `coverage_html/` (coverage HTML embeds source), `coverage.json`, `coverage.xml`, `.coverage` and `test-output.log`
  join `_NEVER_SHIP_EXCLUDES`, and the purge after each library sync removes copies a prior sync left, `.test-sandbox/`
  included (bd `Audiobook-Manager-b0my.10`)
  - `library/tests/` and `pytest.ini` still ship: pytest runs against a deployed library on a VM

- **Every upgrade refreshes the installed `uninstall.sh`; `dev/` no longer ships to production**: `upgrade.sh` copied
  neither, so an install kept the uninstaller from its first install — with deletions the repo had since made safe,
  and without the unit directory `/usr/local/lib/systemd/system` (bd `Audiobook-Manager-b49`)
  - `upgrade.sh` `install_uninstaller` copies it every upgrade; a failed copy is reported among the failed steps.
    `install.sh` plants it for system and user installs
  - `dev/` (it starts the dev server) is an `OBSOLETE_ROOT_PATHS` entry: the upgrade removes a stale copy after its
    backup
  - `uninstall.sh` removes the command links and the Caddy site, page and status files it installed (a page only
    when it carries this app's title), reloads Caddy and reports what happened; every deletion goes through a
    guarded helper. As root it puts the system directories first in `PATH`
  - `install-manifest.json` lists the services in `systemd/` and the `audiobook-maintenance` command; a test keeps
    it matched to what the installers install
  - A failed GitHub-release upgrade no longer says the target is unchanged: it may be in a partial state

- **`audiobook-embed-covers` works on a system install**: the command links straight to `scripts/embed-cover-art.py`,
  whose `python3` shebang is the system interpreter without `mutagen`, so every call — `--help` included — exited 1
  with `mutagen is required`; the script now re-runs itself once under the app venv beside it
  (`<app>/library/venv/bin/python`) (bd `Audiobook-Manager-b0my.11`)
  - A user install's venv wrapper is now named `audiobook-embed-covers` too, not `audiobook-embed-cover`
  - It reads `AUDIOBOOKS_LIBRARY` and `AUDIOBOOKS_LOGS` through `library/config.py` (environment, then
    `audiobooks.conf`); it read only the environment, so run by hand it looked in the built-in `/srv/audiobooks/Library`

- **Every installed command answers `-h`/`--help` before doing any work**: `audiobook-convert --help` started a second
  converter loop, and `audiobook-api`, `-web`, `-import`, `-scan`, `-start`/`-stop`/`-enable`/`-disable`, `-download`
  and `-move-staged` would likewise have acted; the 23 commands without their own parser now open with a help guard
  ahead of config loading, locks and logging (bd `Audiobook-Manager-h6e`)
  - New `scripts/check-commands-help.sh`: the post-upgrade check runs each installed command with `--help` under a
    10 s timeout and fails on a hang or a changed service PID; it runs as `audiobooks` and refuses root, since the
    service account can rewrite the commands it runs (bd `Audiobook-Manager-mnbr`)
  - `library/INSTALL.md` service and journal examples use the singular `audiobook-*` names
- **New books downloaded as `.aax` were never converted**: since 2026-10-17 Audible refuses `.aaxc` licences for this
  account (`CustomerThrottled`), so the downloader falls back to `.aax`, which nothing converted
  - The converter rebuilt its queue only for a new `*.aaxc`; `queue_needs_rebuild` now wakes for `.aaxc`, `.aax` and
    `.aa`, empty queue or not
  - `.aax`/`.aa` need the account's activation bytes: the converter asks audible-cli (`activation-bytes`) once per
    batch that holds such files, keeps the value in memory only and passes it as `--authcode`; when it cannot get
    them it logs one error with a count and leaves those files for the next scan
  - A source that fails to convert waits 24 hours before the next try (marker in
    `${AUDIOBOOKS_VAR_DIR}/conversion-retry/`), so a file that can never convert does not run every scan
  - `build-conversion-queue` derives titles from `.aax` names too (drops `.aax` and `-LC_128_44100_stereo`), so the
    word-set match no longer misses an already converted `.aax` and queues it again
  - The title fallback no longer calls two books the same because their first two words match: *The End of
    Everything* was skipped as *End of Watch*, a Philip K. Dick collection as *Collected Stories of William Faulkner*;
    the rule now needs a converted book's whole main title (before `:` or ` - `, two words or more) to start the new
    title (`converted_main.idx`), which still matches the same book under another subtitle
  - `convert_file` and the helpers moved to `scripts/convert-helpers.sh`, sourced by the converter, so they are tested
    on their own (bd `Audiobook-Manager-xpql`)
- **A book Audible refused was banned forever after one failed attempt**: `download-new-audiobooks` appended the ASIN to
  `audiobook-skip-list.txt` and never tried it again, although Audible's refusals are often temporary (throttling,
  outage); owned books stayed stranded
  - Each failed book is now one row of `${AUDIOBOOKS_VAR_DIR}/audiobook-download-retry.tsv` (ASIN, failure count, last
    attempt, last reason such as `LicenseDenied`) and becomes due again 1 day after its last attempt, doubling per
    consecutive failure up to 30 days; a successful download removes the row
  - One retry batch per day of at most `AUDIOBOOKS_DOWNLOAD_RETRY_PER_DAY` books (default `10`; a value that is not a
    positive whole number falls back to it with one log line), so a backlog clears in days without one bulk burst;
    books that never failed are not capped
  - The first run imports the old skip list as due-now failures and renames it to `audiobook-skip-list.txt.migrated`
  - Each run logs how many books are waiting, how many are due, how many were retried and the next due time
  - The decision logic is in `scripts/download-retry-lib.sh`, installed beside the downloader (bd `Audiobook-Manager-817n`)
- **`audiobook-user` crashed on every subcommand**: `library/auth/cli.py` put only the install root on `sys.path`, so
  its audit module could not import `common_utils` and the command died with `ImportError` before parsing arguments;
  `library/` is now on the path too (bd `Audiobook-Manager-b0my.5`)
- **Maintenance windows ran late, and recurring ones were never announced**: `next_run_at` holds three text forms
  (the browser's `…T…000Z`, the cron result `…+00:00Z`, SQLite's own) and was compared in SQL — as text in the
  scheduler, so a browser-made window was not due until the UTC date rolled over, and through `datetime()` in the
  announcements endpoint, which cannot parse the cron form, so a recurring window never showed its banner
  - Times are now parsed in Python (`library/common_utils/maintenance_time.py`) by the scheduler and the
    announcements endpoint; every form is read as the same moment, an unreadable one is logged and skipped
  - The scheduler and the API write one form, the browser's, for a recurring window's next run and for history
    start times (bd `Audiobook-Manager-bd38.3`)
- **Login shells outside the `audiobooks` group printed `audiobooks.conf: Permission denied`**:
  `/etc/profile.d/audiobooks.sh` sources `lib/audiobook-config.sh` for every account, and the system config is `0640
  root:audiobooks`, so the greeter's session shell wrote the error on the boot console; the loader now skips a config
  file the caller cannot read — silently when a profile script sourced it (a login, or a session launcher's plain
  `sh -c`), with one `not readable … using defaults` line anywhere else; the config's mode is unchanged (bd
  `Audiobook-Manager-ydh6`)
- **Source-link check in `install.sh` and `upgrade.sh` could fire on one host only**: it looked for one
  maintainer's projects-directory name in each `/usr/local/bin/audiobook-*` link target; it now flags any link that
  resolves outside the install prefix, for the managed targets only (`/opt/audiobooks`,
  `/usr/local/lib/audiobooks`) (bd `Audiobook-Manager-2l3`)
- **`scripts/install-hooks.sh` dropped the live-sync commit gate**: it preserved only the `BEADS INTEGRATION` block, so
  every rerun silently removed the `LIVE-SYNC` block live-sync puts after the shebang; both blocks are now carried
  over in place, unbalanced markers of either refuse the install, and a rerun over a current hook reports "already
  installed" (2 new tests, red against the previous installer) (bd `Audiobook-Manager-37x`)

### Security

- **Pillow 13.1.0** — fixes CVE-2026-137940 (bd `Audiobook-Manager-ur75.8`)
- **The config loader no longer exports loader and shell-hook variables** — `lib/audiobook-config.sh` exported any
  identifier key from a config file into the root processes that source it; it now ignores `LD_*`, `BASH_ENV`, `ENV`,
  `PATH`, `HOME`, `PYTHON*`, `PERL5*`, `NODE_OPTIONS`, `TMPDIR` and similar keys with one warning line (none at login)
  (bd `Audiobook-Manager-ur75.7`)
- **The installed application tree and its venv are root-owned**: `/opt/audiobooks` belonged to the `audiobooks`
  service account, yet root runs it (the upgrade helper runs its scripts and pip in its venv; the operator runs its
  commands with `sudo`), so anything running as that account could plant code for root; `install.sh` and `upgrade.sh`
  now set the whole tree `root:root` (directories 755, files 644, executables 755 — services only read it), the app
  venv's pip runs as root, and the audible-cli venv, which only the service account runs, is never pip-installed as
  root (bd `Audiobook-Manager-mnbr`)
  - A TLS key kept inside the tree (the default `library/certs`) is `root:audiobooks` 0640, so the proxy, which
    runs as the service account, can still read it
  - A TLS key left in `library/certs` when the proxy loads its key from elsewhere is locked to `root:root` 0600;
    the cert dir in use is resolved from the installed config, and a symlinked key is never touched
    (bd `Audiobook-Manager-ur75.5`)
  - Dev leftovers from old full-tree installs (`CLAUDE.md`, audit reports, Playwright and coverage output, `dist/`)
    are removed from the install root, and `converter/AAXtoMP3` is installed executable

- **A GitHub upgrade installs only a verified release of the expected repository**: the repository came from
  `.release-info` in the install tree, which the service account can write, and the tarball was extracted unchecked,
  so the root upgrade helper could be made to install code of the account's choosing; `.release-info` now counts only
  when root owns it and its directory and no one else can write either, the API URL is always built from a validated
  repository name, the download must be that repository's release asset, and the tarball's sha256 must match GitHub's
  asset digest (or the release's `.sha256` file) before extraction (bd `Audiobook-Manager-ur75.3`)
  - `bootstrap-install.sh` checks the same `.sha256` before extracting; release downloads fail on an HTTP error
    instead of saving the error page
  - The requested version (from the request file) must be a plain dotted number, and a download URL with `..` or `.`
    segments is refused, so neither can steer the fetch to another repository
  - The release is downloaded into a temp directory under `/tmp` whatever `TMPDIR` says

- **The root upgrade helper takes code only from a project tree the service account cannot write**: the API (running as
  `audiobooks`) writes the helper's request, so a compromised service account could name any directory, and root would
  source its migrations and install its scripts; `scripts/upgrade-helper-process` now refuses a project tree holding
  anything owned by, group-writable for, or world-writable to `audiobooks`, or sitting under such a directory, before
  any service stops (bd `Audiobook-Manager-ur75.2`)
  - Snapshot directories, venvs and `.beads/` are not scanned: no upgrade copies or runs anything from them
  - The path must already be canonical: one through a symlink is refused, since `upgrade.sh` receives the path as
    given and a link could be repointed after the check
  - A dangling symlink (a fresh checkout's `library/web-v2/covers -> ../covers`) is judged by where it points: inside
    the tree it is fine, outside the tree or into an unscanned directory it is refused
- **The root upgrade helper no longer follows paths in the service account's control directory**: it wrote its
  status file there as root and then chowned and chmodded it, so a symlink planted by `audiobooks` made root overwrite
  any file and hand it to group `audiobooks` at mode 660; the status write and the request read now run as
  `audiobooks` (`runuser`), the control directory is refused if it is a symlink and is only created when missing, and
  the Caddy status mirror is written only into a directory no one but the helper's own user can write
  (bd `Audiobook-Manager-ur75.4`)
  - `upgrade.sh`'s preflight report (both the project and the GitHub `--check` paths), which the helper's root run
    writes into the same directory, is now written and renamed into place by `audiobooks` too; the directory, when
    created, is chowned without following links

- **Docker `openssl` pin advanced to the current Trixie security level**: `Docker Build Check` failed because
  Debian replaced `3.5.7-1~deb13u3`; pinned `3.5.10-1~deb13u1`, re-captured against the digest in `FROM` (the other
  five pins are current). Verified by building the full image as CI does — `openssl version` reports 3.5.10
- **web-v2 lint dependencies past two advisories**: `minimatch` override raised `11.0.1` → `11.0.10` (quadratic
  pattern compile, GHSA-cf2h-pxjq-68xw, Dependabot #14; `escape()` mismatch, GHSA-c859-jr93-m5j4) and `cross-spawn`
  `7.0.6` → `7.1.2` (Windows argument injection, GHSA-ghv9-86vm-4v8m and others) — dev-only, used by ESLint; lint
  output identical on the same files
- **AAXtoMP3 never prints decryption keys**: the decoding banner printed the activation bytes (`auth_code`) whenever
  `--loglevel` was above `0`, and the debug dump printed `auth_code`, `aaxc_key` and `aaxc_iv`; the banner no longer
  carries the value and the dump shows `<hidden>` (bd `Audiobook-Manager-xpql`)
- **WebSocket tunnel no longer forwards client address headers**: `proxy_server.py` copied a tunnelled request's
  headers to the API unchanged, so a network client adding `Upgrade: websocket` (with or without a forged
  `X-Real-IP` / `X-Forwarded-For`) was treated as localhost by `@localhost_only` and `@admin_or_localhost` routes; the
  tunnel now drops client forwarding headers and writes the observed address, as ordinary relays already did
  (bd `Audiobook-Manager-ur75.1`)
- **Host login, QA login and a vendor account name no longer in the tracked tree**: owner, rename and reporter
  examples use `<deploy-user>`, `user1`/`user2` or "the operator", and the BrowserStack service-account name and a
  personal credentials path are gone from the diagnostics; the guard map refuses all three on new lines; author
  credit is unchanged pending bd `Audiobook-Manager-0fh2`; history not rewritten (bd `Audiobook-Manager-7o9`)
- **minimatch 11.0.1 forced in `library/web-v2`** (Dependabot alert #13, `GHSA-g3hv-75wg-m249`, medium — globparts
  amplification DoS): `package.json` `overrides` pins `minimatch` to `11.0.1` under eslint, whose 10.x line still
  declares `^10`; dev-only lint tooling, nothing shipped — eslint lints the same 22 files with identical findings before
  and after, and still fails on a planted `no-undef`; adds `@isaacs/nonrecursive-glob-match` 1.0.3 (minimatch's own
  dependency, same publisher, no install scripts); drop the override once eslint accepts minimatch 11
  (bd `Audiobook-Manager-ke5`)
- **Installation values scrubbed from the tracked tree** (public repo): VM addresses, tunnel and production hostnames,
  storage paths, a personal key path and the maintainer's domain replaced with placeholders in `CHANGELOG.md`, plans and
  test fixtures (`example.org`); `scripts/generate-requirements-lock.sh` no longer records the source host's
  address in `library/requirements.lock` (`test_requirements_lock.py` asserts it); earlier scrubs (8.3.1 and one
  before it) were undone within months because nothing enforced them — the guard above now does; history not
  rewritten (bd `Audiobook-Manager-52o`)
- **A household member is no longer named in the tracked tree**: 46 lines across 16 files — code comments in
  `streaming-translate.js`, `subtitles.js`, `version-poller.js`, `streaming_translate.py` and
  `stream-translate-worker.py`, CSS comments, test docstrings, plans and `CHANGELOG.md` — now say "the listener" or
  "a listener's"; the guard map gains a word-bounded, case-insensitive key, so the name is refused on any new line
  while words that merely contain it pass; history not rewritten, with the person's agreement; every account name
  of the production library joins the map the same way (an apostrophe after a name does not count, so contractions
  pass) — existing mentions of the maintainer's and the QA login stay until bd `Audiobook-Manager-7o9`
  (bd `Audiobook-Manager-kkd`)
- **CI installs web-v2 dependencies with `--ignore-scripts`**: the ESLint job's `npm ci` ran lifecycle scripts, which
  the runner's npm allows by default; eslint needs none
- **Host-specific notes can no longer be tracked by accident**: `.gitignore` covers `.claude/rules/local-*.md` and
  `.claude/docs/local/`
- **VM test manifest is local-only**: `vm-test-manifest.json` is gitignored and untracked; the tracked template is
  `vm-test-manifest.example.json` (placeholders only) — older revisions of the tracked file once carried the test-VM
  password, since rotated. Neither file may hold a password; `ssh_config.password_source` points to
  `with-secret VM_PASSWORD -- <command>` for non-SSH access, and the QA modules say to copy the template locally;
  `scripts/hooks/pre-commit` exempts that one template by exact path (it documents a default VM install's paths)

## [8.7.1] - 2026-10-20

### Added

- **live-sync baseline**: an empty `live-sync.conf` and the live-sync pre-commit gate, so a file this project
  later keeps on NVMe has a managed home; `live-sync audit` reports any unmanaged dependency
- **`LocalGPUWhisperSTT` accepts an https base URL and bearer token**: new `AUDIOBOOKS_WHISPER_GPU_URL` (http/https
  only, overrides `HOST`/`PORT`; userinfo, query and fragment are rejected without echoing the value) and
  `AUDIOBOOKS_WHISPER_GPU_TOKEN` / `AUDIOBOOKS_WHISPER_GPU_TOKEN_FILE` (sent as `Authorization: Bearer`, with a
  once-per-process warning per endpoint when it would travel over plain http) make TLS-fronted rented-GPU endpoints
  reachable — logs show `scheme://host[:port]` only, `scripts/smoke_probe.sh` honours the URL, and with neither key set
  the provider still uses plain `http://host:port` with no auth header (Audiobook-Manager-h2v)

### Changed

- **Every shell deletion target is guarded**: each `rm` and `find -delete` in 36 scripts (`install.sh`, `upgrade.sh`,
  `uninstall.sh`, `scripts/*`, `converter/*`, `dev/*`, `library/scripts/*` and others) now names a `"${VAR:?}"`
  expansion, so an empty or unset variable aborts instead of deleting from `/` or the working directory; traps and
  paths where the variable can legitimately be empty (`AAXtoMP3`, `reconcile-filesystem.sh`,
  `translation-drain.sh` `judge_lost_job`) test emptiness first, and `upgrade.sh` purges leaked dev artifacts with a `find -print0` loop in place
  of `-exec rm` — behaviour with the variable set is unchanged
- **`AGENTS.md` regenerated from the house template**: bd command list now `bd orphans`/`bd lint`/`bd stale` in place of `bd preflight`; `bd doctor` marked unsupported in embedded mode (bd 1.0.3 prints troubleshooting only); blank line added before the prompting-commands list and a spaced table separator (markdownlint MD032, MD060)
- **`VLLMTranslator.translate` complexity**: split into `_lookup_memory`, `_translate_chunk`, `_settle_item`,
  `_recover_chunk` and `_report_failures` (radon D 23 → B 8) — behaviour, log lines and exception types unchanged;
  eight characterization tests pin chunking, TM merge, tier fallback, the recovery-warning reason, a recovered chunk
  followed by a normal one, and failure reporting (Audiobook-Manager-ccr)
- **Mutation gate covers the cover-sweep guard**: `backend/import_to_db.py` (`_cleanup_orphaned_covers`, the
  implausible-sweep refusal) joins the `mutmut` scope, the allowlist drops from 21 to 10 entries that are all genuine
  equivalent mutants, and new tests pin the sender-refusal messages and the freed-space report (Audiobook-Manager-6y9;
  the rest of the file is tracked as Audiobook-Manager-71j)
- **Translation docs describe the live architecture**: `ARCHITECTURE.md`, `MULTI-LANGUAGE-SETUP.md`,
  `STREAMING-TRANSLATION.md` (and `.zh-Hans.md`), `SERVERLESS-OPS.md`, `SAMPLER.md` and `README.md` now document
  `VLLMTranslator` (Qwen3-8B on vLLM), faster-whisper over the `127.0.0.1:8765` tunnel and the `scripts/gpu-node.sh` +
  `scripts/gpu-budget-guard.sh` workflow — billing starts at `up`, so the guard is started immediately after it with a
  `--cap`; replaces the "no backend works" and "Vast.ai was never enabled" claims, marks RunPod serverless historical,
  states the real `SAMPLER STALE` threshold (3 days), notes the warmth probe covers RunPod only (zombie tracked as
  Audiobook-Manager-hu8), and drops an unsupported Apple Silicon claim (Audiobook-Manager-am2)
- **`library/launch-v2.sh` is dev-safe**: reads the project `config.env` (template: `config.env.example`, every path
  pinned under `${PROJECT_DIR}` with state in the gitignored `.dev-state/`) with environment variables taking
  precedence, sets `AUDIOBOOKS_SKIP_SYSTEM_CONFIG` so `library/config.py` never reads the installed or user
  `audiobooks.conf` (and raises if that flag is set without a project `config.env`), and sweeps every exported
  path-like variable — colon lists element by element — with `realpath -m`, refusing `/var/lib/audiobooks`,
  `/srv/audiobooks`, `/opt/audiobooks` and `/etc/audiobooks`; it refuses to start without a dev config instead of
  defaulting to production ports and paths, stops the servers it started on exit or Ctrl+C, skips the browser when
  `NO_BROWSER` is set or there is no display, and docs, setup messages and the UI hint (new `library.js.runHint` key in
  `en` and `zh-Hans`) point at it (Audiobook-Manager-njt)

- **Dependency sync runs `pip install --upgrade` before any file is copied**: `upgrade.sh` syncs the venv against
  the project's `requirements.txt` ahead of the code, VERSION and migrations, so raised `>=` floors (CVE fixes) now move
  an existing venv — a failure restores the previous package set and aborts with the old install untouched, an
  interrupted rebuild is recovered from `venv.pre-upgrade` (completion marker), requirements and the rollback freeze
  reach the venv owner as a staged world-readable file (works under `sudo -u audiobooks` and from a private
  `--from-github` dir), the sorted freeze is recorded at `library/.installed-requirements.txt`, and each deploy prints
  the added/removed/changed packages against the venv as it stood before the sync. Proven on the dev VM over real
  `sudo`: 8.4.3.7 → 8.7.1, `urllib3` 2.7.0 → 2.8.0 shown as `~ urllib3 2.7.0 -> 2.8.0`, and a bogus requirement
  aborted with an identical package fingerprint restored (Audiobook-Manager-gwq). The first web-UI upgrade after this
  release still runs the previously installed `upgrade.sh`; the new ordering applies from the next one
- **Same service set stopped by CLI and web upgrades**: `AUDIOBOOK_STOP_ORDER` now includes `audiobook-scheduler`,
  `audiobook-stream-translate` and the translation-monitor timers, and matches the helper's list (test-enforced), so
  pip never rewrites the venv under a live Python service

- **Release-tested dependency lock**: `library/requirements.lock` pins the exact package set a VM ran and is applied
  as a pip constraint (`-c`) by `upgrade.sh`, both `install.sh` paths and the Dockerfile — production installs what was
  tested instead of the newest versions the `>=` floors allow. `scripts/generate-requirements-lock.sh <vm-ip>`
  regenerates it (from the test VM at release time) and refuses a lock below any `requirements.txt` or
  `requirements-docker.txt` floor; `library/tests/test_requirements_lock.py` fails CI when a floor is raised or a
  requirement added without regenerating; a missing lock warns and falls back to floors only, and the sync summary says
  whether the lock was applied

### Removed

- **Dead launchers**: root `launch.sh` (ran the nonexistent `api.py`) and `library/launch.sh` (served the removed
  `library/web/`) — nothing executed either (Audiobook-Manager-njt)

### Fixed

- **Pre-rename CLI copies no longer shadow the current scripts**: early installs copied `build-conversion-queue`,
  `find-duplicate-sources` and `monitor-audiobook-conversion` into `/usr/local/bin` as regular files; later releases
  link them as `audiobook-build-queue`/`audiobook-find-duplicates`/`audiobook-monitor` but never removed the old
  copies, so a manual `build-conversion-queue --rebuild` ran the January 2026 title-matching version — the
  `upgrade.sh` audit gains `remove_pre_rename_bin_copies`, which removes an old copy only when it is a regular file
  and its `SCRIPT_ALIASES` link points into this install's `scripts/` (`test_upgrade_pre_rename_bin_copies.py`)
- **`--vm` suite green on a deployed install**: run against `/opt/audiobooks` it gave 33 failed and 9 errors, none
  from product code — tests needing repo-only files (`scripts/hooks/pre-commit`, `scripts/install-hooks.sh`,
  `data-migrations/*.sh`, root `upgrade.sh`) now carry `requires_repo_source`, the five XTTS tests that take the
  `requests_mock` fixture skip when that dev dependency is absent, and `TestGunicornConfig` passes `PYTHONPATH`
  through to its child interpreter (5417 passed, 0 failed on the test VM)
- **Docker build red on 2026-10-14 — `curl` pin bumped to `8.14.1-2+deb13u7`**: a Debian security update moved
  `libcurl4t64` to `deb13u7`, and the pinned `curl=8.14.1-2+deb13u5` depends on exactly `deb13u5`, so apt
  refused to resolve (`curl : Depends: libcurl4t64 (= 8.14.1-2+deb13u5) but 8.14.1-2+deb13u7 is to be installed`)
  — all other `Dockerfile` pins re-captured against the `FROM` digest and unchanged
- **`Python Security & Quality` CI red since 2026-10-12**: newer tool releases, not new code — `b493061` passed 2026-10-08 and failed 2026-10-12 unchanged
  - `ruff format` 0.17.0 wraps the over-long `_dup_sql` f-string in `library/backend/api_modular/duplicates.py` (formatting only; `nosec`/`nosemgrep` markers kept)
  - mypy: `importlib` spec narrowing in `test_translation_two_stage.py`, a named recorder replacing `append(a) or 1` in `test_streaming_translate.py`, an asserted regex match in `test_gpu_node_deadman.py`, `driver: webdriver.Remote` in `test_player_navigation_persistence.py` — 12 errors to 0
  - bandit: `# nosec B103`/`B602` with reasons on `test_real_pip_as_other_uid_cannot_read_dev_stdin` — the 0o755 tempdir and the shell's `<`/`|` stdin feed are what the test exercises (2 findings to 0)
- **Obsolete install-root files purged**: `OBSOLETE_ROOT_PATHS` in `scripts/install-manifest.sh` lists the stale
  root scripts, caches, screenshots and the dev-only `scripts/purge-users.sh` — the reconciler removes them only from a
  real install (never a git checkout, the project tree, `/`, or through a symlinked parent; parent re-checked before each
  removal) and `library/certs` is deliberately kept (Audiobook-Manager-soo)
- **Caddy status mirror and directory**: `upgrade-status.json` is removed on every exit path of
  `upgrade-helper-process` (immediately on failure, no-op and signal; after a 5 s grace only on success) — a stale
  "complete" file from a no-op check had lingered since May; `AUDIOBOOKS_CADDY_DIR` (environment, installed config,
  then `/etc/caddy`) feeds `__CADDY_DIR__` in `caddy/audiobooks.conf`, and `unavailable.html` is installed beside
  `maintenance.html`
- **TLS key mode in the Docker entrypoint**: `docker-entrypoint.sh` now creates `server.key` as `600`
- **`${VAR}` references in path settings expand or fail loudly**: `AUDIOBOOKS_LIBRARY="${AUDIOBOOKS_DATA}/Library"`
  reached services literally because systemd's `EnvironmentFile=` never expands `${…}`, so units whose
  `WorkingDirectory` is the install root created `/opt/audiobooks/${AUDIOBOOKS_DATA}/Library` — `library/config.py`
  and `lib/audiobook-config.sh` now expand references in dependency order for path settings only (built-in defaults
  included, identical on both sides), write expanded values back for direct `os.environ` readers, and refuse a cycle,
  an undefined variable or any surviving `$`; the shell loader no longer `eval`s config values (a `$(command)` in
  `audiobooks.conf` used to execute, including in every login shell via `/etc/profile.d`); the reconciler reports, and
  in enforce mode atomically rewrites after a private sibling backup, such lines in the installed config, resolving only
  from the file's own keys and the service layout, never the operator's environment. Proven on the dev VM: 3 such
  lines → 0, services running (Audiobook-Manager-1sk)
- **Shell defaults follow `AUDIOBOOKS_VAR_DIR`**: `AUDIOBOOKS_DATABASE`, `AUDIOBOOKS_COVERS` and `AUDIOBOOKS_RUN_DIR`
  derive from it exactly as `library/config.py` already did; on an install that moved `AUDIOBOOKS_VAR_DIR` while the data
  stayed under the default, the reconciler prints a report-only `DATA LOCATION MISMATCH` warning and never moves or
  creates anything
- **Pre-commit hardcoded-path guard**: `scripts/hooks/pre-commit` iterates `FORBIDDEN_PATTERNS` over every staged file
  and refuses newly added `/srv/audiobooks`, `/var/lib/audiobooks` and `/run/audiobooks` literals, naming the
  `lib/audiobook-config.sh` variable to use — only added lines are judged (renames, type changes and `++` lines
  included), user git config (`color.ui`, `-diff` attributes) cannot blind it, a failing `git diff` refuses the commit,
  and an appended beads block still runs; `scripts/install-hooks.sh` preserves an existing `BEGIN/END BEADS
  INTEGRATION` block and refuses unbalanced markers (Audiobook-Manager-pri)
- **Duplicates API path fallbacks**: `duplicates.py` falls back to `AUDIOBOOKS_DATA`, `AUDIOBOOKS_LIBRARY` and
  `AUDIOBOOKS_SOURCES` from `library/config.py` instead of `/srv/audiobooks` literals — a relocated library no longer
  gets a silently wrong `allowed_bases`, and env vars are still read per request (Audiobook-Manager-hi0)
- **Maintenance page's upgrade-progress panel never rendered**: inside Caddy's `handle_errors` the
  `upgrade-status.json` response kept the upstream's 502, and `maintenance.html` reads it with `r.ok`, so the panel
  discarded it on every Caddy — it is now answered 200 (the pages keep the 502/503); one `audiobook_error_pages`
  snippet serves `maintenance.html` while an upgrade runs and `unavailable.html` ("Be Right Back") for any other
  outage, falling back to `maintenance.html` on installs without it (Audiobook-Manager-cxm, -a49)
- **Markdown lint ran without the project rules everywhere but here**: `.gitignore`'s `.markdownlint.*` hid
  `.markdownlint.json`, which the tracked `.markdownlint-cli2.jsonc` loads — a fresh checkout reported 4,719 `MD013`
  findings against 0 locally; the rule file is now tracked
- **CI lint failure**: ruff `I001`/`F401` in `library/tests/test_cachebust_automation.py` (unused `os` import, unsorted
  block) had failed Python Security & Quality since 2026-10-07
- **Stale Cloudflare credential guidance in `etc/audiobooks.conf.example`**: the comment claimed the legacy
  `CF_TOKEN_FILE` Global-API-Key path was "still honoured", but it was removed in v8.4.3 and
  `_resolve_cf_auth_headers()` reads only the scoped token. The example now leads with the derived
  `/run/audiobooks/cloudflare-purge-token` (regenerated by `derive-service-secret` at every start, so it cannot drift)
  and documents a hand-made file only as a fallback that must be re-copied after each rotation
  (Audiobook-Manager-ac2)
- **Regression tests for the reconciler's credential-mode check**: `test_install_manifest_reconciler.py` now covers the
  `_norm_mode` numeric comparison in `scripts/reconcile-filesystem.sh` — `0600` vs `stat`'s `600` is not drift, a real
  `0644` is reported (and repaired in enforce mode), and setgid survives the comparison. Falsified by restoring the
  old string compare: 2 tests went red (Audiobook-Manager-nsz)
- **Release tarball ships `uninstall.sh`**: `create-release.sh` copied `install.sh`, `upgrade.sh` and `migrate-api.sh`
  to the tarball root but never `uninstall.sh`, although README documents it as part of the layout — the published
  v8.7.0 tarball has no uninstaller. Added to both the copy loop and the manifest listing; verified by building the
  tarball and listing it

### Security

- **`certifi>=2026.10.19`**: GHSA-6q48-6c7w-9gw2 (critical) — the bundled CA set carried emSign roots whose
  intermediate CA keys were compromised; `certifi` comes in via `requests`, now floored directly in `requirements.txt`
  and `requirements-docker.txt`
- **`pillow>=13.0.0`**: 13.0.0 fixes 6 high and 2 medium advisories in the TIFF, GIF, PDF and EPS decoders (e.g.
  GHSA-c6hw-5grf-ff96 heap read in `TiffDecode.c`); a major version, proven drop-in by the full suite and by TOTP QR
  generation (`auth/totp.py`), the only call site besides an optional cover-size read
- **Dependency floors from Dependabot #186–#190**: `aiohttp>=3.14.4` (3 high advisories, e.g. GHSA-5wr8-gcqf-gqf3
  missing request/header timeout), `cbor2>=6.1.5`, `webauthn>=3.0.1`; dev-only `librt>=0.16.0`,
  `platformdirs>=4.12.3`
- **`requirements.lock` regenerated from the test VM**: the 2026-10-13 lock came from the dev VM (126 extra pins
  for packages nothing here requires, e.g. `mcp`, `starlette`, `pyjwt`, which a `-c` constraint never installs) and
  pinned 10 transitive packages older than production already ran — a deploy would have downgraded `multidict` 6.9.1
  to 6.7.1 (GHSA-54p9-h82j-f925); the new lock (56 packages) was taken after an eager in-floor upgrade on the test VM
  and a green `--vm` suite, downgrades nothing in production, and `pip-audit` finds no known vulnerabilities
- **Spend ledger is owner-only**: `localization/drain_ledger.py` created the ledger `0640`; the drain and the reaper
  both run as the service user, so it is now `0600`, and an existing group-readable ledger is tightened on the next
  write (CodeQL `py/overly-permissive-file`)
- **Keep bd issues local**: `.beads/issues.jsonl` is now gitignored and
  untracked, and bd's `export.git-add` is off — the issue tracker stays on
  the maintainer's machine instead of being published with every commit
- **Guest locale prompt injection**: `/api/translations/by-locale/<locale>` and `/api/translations/collections/<locale>`
  accepted any string as a locale (only `en` was special-cased), so an unauthenticated guest could inject text into
  the vLLM translation prompt and the translation-memory key — the validator is now shared as
  `common_utils.locale_safety.sanitize_locale` and every translation, subtitle, translated-audio, streaming and i18n
  route that takes a locale rejects malformed values with HTTP 400 before any DB or translation work
  (Audiobook-Manager-yyf)
- **Translation queue abuse**: `/api/i18n/activate`, `/api/translation/bump`, `/api/translate/stream`,
  `/api/translate/seek` and every other route that can queue translation work accepted any well-formed locale,
  letting anonymous callers enqueue work for junk locales — these routes now require membership in
  `SUPPORTED_LOCALES` (`en` unchanged) and answer 400 otherwise (whether they should require login at all is
  Audiobook-Manager-gau)
- **Locale barrier at the sinks**: the translation queue worker, the stream segment worker and the vLLM prompt builder
  refuse a malformed locale themselves — a bad `translation_queue` or `streaming_segments` row is marked `failed` with a
  fixed reason instead of being claimed, and `VLLMTranslator.translate()` raises `TranslationUnavailableError` before
  any request or cache lookup
- **`audiobooks.conf` is no longer created world-readable**: `install.sh` wrote it with `sudo tee` under the default
  umask (644 `root:root`) although operators may keep credentials inline in it — it is now created empty as 0640
  `root:audiobooks` (0600 for user installs) before anything is written; the reconciler reports and, in enforce mode,
  corrects the config's owner, group and mode on every install and upgrade, and does the same for every sibling backup
  (`.bak*`, `.orig`, `.backup*`, never `.example`), which it now also creates private. Proven on the dev VM: 644
  `root:root` → 640 `root:audiobooks`, all services running (Audiobook-Manager-1sk)
- **Guests can no longer start translation work**: every route that enqueues or triggers translation, STT or TTS work
  needs a signed-in user — `/api/i18n/activate`, `/api/translation/bump`, `/api/translate/sampler/activate`, `/warmup`
  and `/stop` return 401 to guests, `/api/translate/stream` and `/seek` serve cached chapters and answer 401
  `login_required` otherwise, and `by-locale`, `collections`, `strings` and `on-demand` return cache only
  (`X-Translation-Guest: cache-only`); `POST /api/i18n/reload` is `admin_or_localhost`. A guest opening an untranslated
  book gets a clear not-available state (no audio loaded, play disabled, `player.error.notTranslatedGuest`) instead of
  the previous book's audio, never sends position saves to the server, and no longer sees a false "session expired"
  toast; `AUTH_ENABLED=false` is unchanged (Audiobook-Manager-gau)
- **Translation failure log hygiene**: `VLLMTranslator` logged rejected source text and the rejection reason verbatim,
  allowing CR/LF log-line forging — both now pass through `_safe_log`

## [8.7.0] - 2026-10-02

First published release since v8.4.3.7. The 8.5.0 and 8.6.0 sections below were staged locally and never
published; everything in them ships here.

### Added

- **Semgrep CI workflow** (`.github/workflows/semgrep.yml`): runs `semgrep ci` — Code (SAST), Secrets and Supply Chain — diff-aware on pull requests, full on pushes to `main`, weekly on schedule and on manual dispatch, reporting to the Semgrep AppSec Platform (deployment `gjbr-pm-me`). Engine image pinned `tag@digest`; the sole credential is the Agent (CI) scoped `SEMGREP_APP_TOKEN` org secret — no GitHub App is installed and Semgrep is granted no code access
- **Untranslatable titles explain themselves in the Chinese view**: a book an admin marked untranslatable now carries a note on its card — 「此书无法翻译」 — shown only when the view locale is non-English, where an untranslated card would otherwise read as a bug. Any reader (not only admins) can also flip 「隐藏无法翻译的书籍」 to filter such titles out; the choice persists in `localStorage` and is off by default, because the audio plays perfectly well and hiding a listenable book over a subtitle limitation is the reader's call rather than the app's. Served by `?hide_untranslatable=1` on the public listing endpoint (no auth gate — only *marking* is admin-gated) and the new `translation_excluded` field in the listing payload. 10 tests, including a guard that fails if the filter is ever moved inside an `is_admin` branch, one asserting the Chinese strings actually contain Chinese, and one pinning `COALESCE` so pre-migration NULL rows do not vanish when the filter is on
- **Admin control: mark a title permanently untranslatable** (Audiobook-Manager-536 follow-up): an admin-only checkbox in the book-detail modal excludes a title from every translation queue and workflow, with a mandatory reason recorded alongside who set it and when. Backed by migration 022 (`audiobooks.translation_excluded` plus `_reason`/`_at`/`_by`) and `GET|POST /api/audiobooks/<id>/translation-exclusion`. The flag lives on the book row, **not** the queue: a book merely marked `failed` returns the moment anyone resets failed rows to pending, which happened repeatedly during the September repair campaign. Excluding also retires the book's queue rows to `excluded` in the same transaction
- **`library/localization/exclusions.py`**: the single source every translation entry point consults — `scripts/batch-translate.py` (retires excluded books on each drain), `scripts/verify-zh-corpus.py` (neither reports nor *purges* an excluded book's files, which would destroy the only subtitles it has) and `scripts/sampler-reconcile.py`. Unions the database flag with an operator override file (`/etc/audiobooks/translation-exclude.txt`, example in `etc/`) for seeding an exclusion before import or when the app is unreachable. 16 tests, including the reset-cannot-resurrect property the mechanism exists for

### Changed

- **Lint configuration covers the whole tree**: `.markdownlint-cli2.jsonc` ignored only a top-level `node_modules/` (the
  real one is `library/web-v2/node_modules/`, 1,557 phantom errors) and none of the local scratch files; the yamllint
  config skipped nothing under `.codeql-db/` (1,000 phantom errors from scanner run-info files). `scripts/collect-reference-system.sh`
  now emits a YAML document start, and `docs/reference-system.yml` is regenerated from this host at 8.7.0
- **Changelog comparison links for 8.5.0 and 8.6.0 point at commit ranges**: neither tag exists on GitHub, so the
  tag-to-tag links could never resolve

### Fixed

- **`docs/TROUBLESHOOTING.md`**: the streaming-translation journal command named a unit that does not exist
  (`audiobook-stream-translate-worker`); it is `audiobook-stream-translate`. A root-causes list was numbered 1, 1, 2, 3
- **Docker image: the gunicorn gevent worker could not start** (Audiobook-Manager-r1x): gunicorn 26.2.0 (Dependabot #155)
  imports `packaging` in its gevent worker, and the image had no provider for it — `requirements-docker.txt` never listed
  it and nothing else in the image pulled it in — so `gunicorn -k gevent` died on import, the HTTPS proxy reported
  "failed to start", and the container never became healthy. The host venv was unaffected only because `packaging`
  arrives there transitively. Declared `packaging>=26.0` beside gunicorn in both `requirements.txt` and
  `requirements-docker.txt`. Three things let this ship green and each is closed: the `Docker Build Check` CI job only
  built the image, so it now smoke-runs it and fails unless the image's own `HEALTHCHECK` reports healthy (observed
  failing against a container that exits); the `healthy_container` test fixture *skipped* when the container died, so a
  broken image produced "1 passed, 18 skipped" — it now fails with the container's log tail; and the containerised suite
  itself is proof again: `pytest tests/test_docker.py --docker` → 19 passed, 0 skipped
- **Dependabot auto-merge now waits for every check to go green** (Audiobook-Manager-0xl): `dependabot-auto-merge.yml`
  ran `gh pr merge --auto`, which defers to REQUIRED status checks only — and `main` deliberately has
  `required_status_checks: null` (solo-workflow baseline), so with nothing required it merged the moment a PR was
  mergeable. PRs #155 and #177 landed on 2026-09-29 with `Docker Build Check: FAILURE` on their own heads, and eleven
  Dependabot PRs followed onto a red `main` before anyone noticed. The gate now lives in the workflow itself:
  `.github/scripts/dependabot-merge-gate.sh` polls the head commit's check runs and commit statuses and answers
  `GREEN` / `RED` / `PENDING` (`skipped` and `neutral` are acceptable, anything else is not, and an empty or truncated
  payload is an error — never green); the merge step runs only on `GREEN`, pinned with `--match-head-commit` to the
  exact SHA that was evaluated, and a withheld merge fails the job and comments on the PR naming the failed check.
  `workflow_dispatch` (`pr_number`, `merge`) exercises the same gate against any real PR by hand. 14 tests over real
  API captures — the red #177 head, the green #169 head, an in-flight run on `main` — each shown to fail when the
  clause it watches is broken; `pyyaml` declared in `requirements-dev.txt` for the workflow-wiring tests. Falsified on
  the live pathway with PR #178: a head carrying a red check was observed withheld with the merge requested, and the same
  PR was observed merged by the gate once green — the first live run also caught a `RETURN` trap that fired twice and
  turned a `GREEN` verdict into exit 1, fixed in the same cycle with wait-mode tests through a `gh` shim
- **Docker `jq` and `openssl` pins advanced again to current Trixie security levels**: `Docker Build Check` had been red on `main` since the 2026-09-29 scheduled run with the same dependency conflict as 2026-08-26 — `apt-get upgrade -y` advanced the unpinned `libjq1` past the pinned `jq`, which requires `libjq1` at exactly its own revision. Bumped `jq` to `1.7.1-6+deb13u4` and `openssl` to `3.5.7-1~deb13u3` (also stale), re-captured against the digest in `FROM`; the other four pins were already current. Verified by building the full image as CI does — `jq` and `libjq1` both install at `deb13u4`

### Security

- **`urllib3` floor raised to 2.8.0** in `requirements.txt` and `requirements-docker.txt`: CVE-2026-97689 (CVSS 8.9,
  unbounded chunk-size buffering), CVE-2026-97687 (7.6, HTTPS-proxy TLS configuration ignored) and CVE-2026-97688, all
  published 2026-09-30. A `>=` floor cannot move a venv that already satisfies the old floor, which is why the production
  venv still ran 2.7.0 — this release is deployed with a venv rebuild, and the upgrade tool's behaviour is tracked as
  Audiobook-Manager-gwq
- **Local CodeQL `security-extended` triage: every one of the 82 findings is now fixed or dismissed with a cited reason**
  (Audiobook-Manager-o9s). Ten were real and are fixed, each with a test shown failing when the fix is reverted:
  - `utilities_system.py`: `check_upgrade` went through a weaker path validator than `start_upgrade` although both feed
    the same privileged helper — the weak one is deleted and the strict validator (NUL/`..`/symlink-escape checks,
    resolved real path forwarded) is the only one left; two NUL-byte guards sat *after* the `resolve()`/`realpath()`
    call that raises on a NUL, so they could never fire and the endpoints returned an unhandled 500 — the guards now run
    first and answer 400
  - `streaming_translate.py`: `_sanitize_locale` used `match()` on a `$`-anchored pattern, and `$` also matches before a
    trailing newline — `"zh-Hans\n"` passed; now `fullmatch()`, so a newline-bearing locale cannot become a distinct
    database key or a `.vtt` filename
  - `suggestions.py`: the HTML-stripping regex `<[^>]*?>` was quadratic on a run of `<` — measured 5.2 s at 40,000 and
    20.7 s at 80,000 characters on a body whose length cap applied *after* sanitising; rewritten as `<[^<>]*>`
    (0.9 ms at 80,000)
  - `api_server.py`: `debug=True` was armed by `FLASK_DEBUG` alone; it now also requires the project's explicit
    `AUDIOBOOKS_DEV_MODE` switch, and production never executes the block under gunicorn
  - `vllm_mt.py`: a guest-reachable locale string flowed verbatim into `logger.error`; the sink now goes through a
    control-character-stripping `_safe_log`
  - tests: a dead `verify=False` on a plain-HTTP request removed; two cover-resolver substring assertions replaced by
    exact `urlparse(...).hostname` comparisons
  The other 74 dismissals each name the `file:line` of the constraint that makes the sink safe (int route converters,
  `SUPPORTED_LOCALES` allowlists, `resolve()` + `is_relative_to` containment, sink-side log scrubbers CodeQL does not
  model, one-time TOTP enrolment output, server-side re-checks behind a client-side branch). The ledger is
  `.codeql-db/dismissed.json`, now tracked in git (the directory was wholly ignored, including by the global ignore
  file); a re-scan after the fixes reports 76 results, each matched one-to-one to a ledger entry — the six that vanished
  are the fixed sinks that no longer exist. Two findings outside the triage's remit were filed instead of fixed:
  `GET /api/translations/by-locale/<locale>` validates nothing (Audiobook-Manager-yyf, P1) and `duplicates.py` carries
  hardcoded `/srv/audiobooks` fallbacks (Audiobook-Manager-hi0)

## [8.6.0] - 2026-09-11

### Added

- **vLLM machine-translation provider** (`library/localization/translation/vllm_mt.py`, Audiobook-Manager-r6h): the first backend for the v8.5.0 provider abstraction — Qwen3-8B served by vLLM on a rented GPU node, reached via `AUDIOBOOKS_MT_ENDPOINT` (burst-shaped: set only while a node session is up; unset, the factory returns none and callers degrade as before). Carries the guards the corpus paid for: JSON-array contract with strict length validation (no zip-past misalignment), per-item zh:en character-ratio band 0.18–0.60, CJK-fraction ≥ 0.30 output gate (makes the bd-536 English-as-Chinese class unstorable), identity rejection, `en-zh.yaml` glossary applied in-prompt, translation-memory integration via `memory.py`, and `strict=True` refusal semantics
- **Vast.ai GPU-node lifecycle tool** (`scripts/gpu-node.sh`): operator runbook in one script — `search`/`up`/`status`/`tunnel`/`down`/`bootstrap-status` against the Vast.ai API, bootstrapping `vllm/vllm-openai` + the whisper service on a verified 1× H100 SXM (~$1.74 per GPU-hour measured). API key rides a 0600 curl config via `with-secret`, never argv; `down` is label-scoped with confirmation
- **zh-corpus verify/purge tool** (`scripts/verify-zh-corpus.py` + `library/tests/test_verify_zh_corpus.py`): permanent home for the bd-536 audit — CJK-fraction classifier (corrupt < 2%, suspect < 30% non-ch0, chapter-0 boilerplate exempt), read-only audit mode that exits non-zero on findings, and a `--delete-corrupt --yes` purge proven surgical by tests (only corrupt rows and files go; the resumable batch driver then re-translates exactly those chapters)

### Changed

- **`whisper_gpu_service.py` swapped to faster-whisper** (`BatchedInferencePipeline`, `WHISPER_BATCH_SIZE` env, default 16): same `/health` + `/transcribe` HTTP contract, zero client changes — the measured difference is ~10–15× realtime (openai-whisper reference) vs 144.9× (faster-whisper batch 32 on H100), which is the difference that makes burst translation affordable. `extras/whisper-gpu/setup.sh` dependency checks updated to match
- **`translation/factory.py`** now resolves the backend at call time from `AUDIOBOOKS_MT_ENDPOINT`/`AUDIOBOOKS_MT_MODEL` — documented in `install.sh` (both config blocks) and `etc/audiobooks.conf.example`

### Removed

- **`localization/metadata/` package** (Audiobook-Manager-sgn): `MetadataLookup`, `BookMetadata` and the `DoubanClient` had zero production callers — the orchestrator was exported and documented but never wired into any runtime path, and Douban's Books API has been access-restricted since 2019 so its key (`AUDIOBOOKS_DOUBAN_API_KEY`, also removed from `localization/config.py`) was unobtainable anyway. Localized book metadata is served by the on-demand translation endpoints; `test_localization_metadata.py` deleted with the package

## [8.5.0] - 2026-09-11

### Added

- **Machine-translation provider abstraction** (`library/localization/translation/`): `base.py` defines the `TranslationProvider` ABC (`translate`, `translate_one`, `name`, `degraded`/`degraded_texts`, `TranslationUnavailableError`) mirroring the STT/TTS provider layers; `factory.py` `get_translation_provider()` returns the configured backend — currently `None`, so pipelines emit source-language output only and on-demand endpoints return 503 `No translation provider configured`; `translation_provider_name()` supplies row provenance for the `translator`/`translation_provider` columns at persist time
- **Provider-neutral translation memory** (`library/localization/translation/memory.py`): `hash_source`/`tm_lookup`/`tm_store`/`prune_translation_memory` extracted from the removed vendor module — the `string_translations` cache and its ~25k rows survive provider changes; `tm_store` refuses identity pairs (translation equal to its source) so a degraded pass-through can never be cached as a real translation (Audiobook-Manager-xiy class)
- **Source guard: no DeepL, anywhere** (`library/tests/test_source_guards.py` §6): scans `library/`, `scripts/`, `systemd/`, `lib/`, `etc/`, `caddy/`, `install.sh`, `upgrade.sh`, `config.env` for any occurrence of the vendor token in runtime code (`deeply` exempt, applied migrations and the teardown exempt by name) — the "provably unable to reach the vendor" requirement of Audiobook-Manager-4uj, falsified both directions
- **New test module** `library/tests/test_translation_provider_layer.py`: 16 tests covering the factory, hash convention parity with `backend.api_modular.translations._hash_source`, TM round-trip/identity-rejection/prune, pipeline degradation to source-only VTT, and the provider ABC contract

### Changed

- **Translation call sites are provider-agnostic**: `localization/pipeline.py`, `backend/api_modular/translations.py` (all five on-demand/batch/collection/string paths), `subtitles.py`, `streaming_translate.py`, `localization/queue.py` and `scripts/batch-translate.py` now consult `get_translation_provider()` instead of testing for a vendor API key, and write the provider's name (or `NULL`) as row provenance instead of a hardcoded `'deepl'` literal
- **`localization/config.py`**: `QUOTA_DB_PATH` renamed `TRANSLATION_DB_PATH` (it backs the translation memory, not a vendor quota); `STT_PROVIDER` valid values are now `whisper`, `local-gpu`, `auto`
- **`MetadataLookup` is Douban-only** (`localization/metadata/lookup.py`): the MT metadata fallback is gone; `BookMetadata.source` is `admin` or `douban`. Filed Audiobook-Manager-sgn — the class has no production caller
- **`glossary/en-zh.yaml`** retained as the curated en→zh terminology asset for any future MT backend; its vendor-specific header and glossary-slot mechanics were rewritten

### Removed

- **DeepL integration, entirely** (Audiobook-Manager-4uj — measured cost for the remaining corpus was $3,350–$16,800 against ~$315 of burst GPU time): `localization/translation/deepl_translate.py`, `quota.py`, `glossary.py` (the `/v2/usage` and `/v2/glossaries` HTTP clients), `localization/stt/deepl_stt.py`, the `/api/admin/localization/quota` endpoint, the `provider` field on `POST /api/translations/batch`, the `AUDIOBOOKS_DEEPL_API_KEY` config key (from `install.sh` — both duplicate blocks — `etc/audiobooks.conf.example`, and the release-requirements manifest), the `deepl` STT provider option, five vendor test modules, and all ~130 vendor entries in `mutants-allowlist.txt`. Existing translations are untouched and keep serving; historical rows keep `translator='deepl'` as accurate provenance
- **`deepl_quota` table**: dropped by migration 021 (`backend/migrations/021_drop_deepl_quota.sql`), executed in-code at API startup by `backend/api_modular/legacy_teardown.py::migrate_drop_legacy_quota` — the one runtime module exempt from the source guard, because the teardown must name the table it drops

### Security

- **Leaked vendor key removed from the installed config** (Audiobook-Manager-6d5): the cleartext key line was deleted from `/etc/audiobooks/audiobooks.conf` and all conf-loading services restarted — verified live by exercising `POST /api/translations/on-demand` and observing the degraded no-key path. Vendor-side deactivation (permanent, console) is the remaining operator step; code removal plus deactivation moots the FILE-pointer migration the issue originally called for

## [8.4.3.7] - 2026-08-28

### Added

- **VM lifecycle automation** (`.claude/rules/vm-lifecycle.md`): the dev/QA/test VMs are booted for a specific job and shut down after, rather than idling. `~/.claude/bin/vm-session up <vm>` starts a VM, waits for SSH and prints its address; `down` shuts it down **only if we started it** — a VM the operator brought up by hand is never touched, verified by removing the marker and watching `down` decline while the VM kept running. A `SessionEnd` hook runs `vm-session reap` as a safety net, so a session that dies mid-way still releases the VMs it booted. The helper also filters loopback and link-local from `virsh domifaddr`, which previously reported `127.0.0.1` first for these guests — pointing a remote deploy at that address aims it at the host

### Changed

- **Mutation-testing scope extended to the guard modules** (`Audiobook-Manager-6y9`): `deepl_translate.py` and `common_utils/mail_identity.py` join `quota.py` — 778 mutants, 529 killed, 249 survived, 0 uncovered. The gate lives in `ci.yml`, which already runs on push, nightly at 05:00 UTC and on dispatch, so it gets both cadences by placement. At 2m6s for 322 mutants it stays well inside the 4m30s the Python Tests jobs take in parallel, so the wider scope costs no wall-clock on a push

- **Branch protection: required status checks removed, everything else kept**: `main` keeps required signed commits, no force-push, no deletion and conversation resolution. The 12 required status checks were dropped because they protected nothing here — the repository is public with exactly one collaborator holding push access, so an unauthorised user cannot push regardless, and with `enforce_admins: false` the checks only emitted `Bypassed rule violations` on every direct push. Secret scanning, push protection and Dependabot alerts remain enabled, and Actions default to read-only permissions

### Fixed

- **Tests derived from surviving mutants, not from re-reading the code** (`Audiobook-Manager-6y9`): mutation testing found live mutants inside guards that a full green suite had pronounced verified. `resolve_sender` 25 → 16 survivors, `_invalidate_glossary` 13 → 6, `_merge_translations_into_output` 14 → 7. The new tests pin what the old ones never looked at: that a refusal message names the variable, the mechanism and the fix (the operator's only signal when mail refuses); that `rsplit("@", 1)` is load-bearing, since `split` would read `a@b@localhost` as domain `b@localhost` and **accept** it; that glossary invalidation clears the in-memory id, the persisted id, and leaves `_glossary_resolved` True so the retry cannot re-attach a glossary; and that every identity result in a batch is skipped, not just the first

- **The nightly credential sweep failed on a function signature**: `security-checks.yml` matched `(api.?key|password|token|secret).*=.*["'][a-zA-Z0-9]{16,}["']`, and the `.*` between the keyword and the `=` meant any line that merely *mentioned* a credential word and also contained a 16-plus character quoted string matched. The scheduled run is a full-tree sweep (push runs scan only added lines), so it flagged `library/auth/cli.py:62` — `def generate_totp_uri(..., secret: bytes, issuer: str = "AudiobookLibrary")`, where the "credential" is a TOTP issuer label that is exactly 16 characters. The keyword must now be the **assignment target**, with an optional type annotation that may not contain a comma — a comma is precisely what let a parameter list through. Verified against six real-secret shapes (`API_KEY = "…"`, `self.api_key="…"`, `password: str = "…"`, `TOKEN='…'`, `client_secret = "…"`, `some_token: str = "…"`), all still caught, and the false positive no longer matches; the full-tree scan goes from 1 match to 0, and re-fires when a secret is planted

## [8.4.3.6] - 2026-08-27

### Added

- **Mutation-testing gate in CI** (`Audiobook-Manager-d39`): `scripts/mutation-gate.py` runs mutmut over `library/localization/translation/quota.py` and gates on the **counters**, not the tool's exit code — mutmut exits 0 both when every mutant was caught and when none was ever generated, so the raw command is not a gate. The script asserts independently that mutants exist, that some died (zero kills means the test command is broken inside the `mutants/` copy, not that the suite is weak), that the stats and the survivor listing agree, and that every survivor is named in `library/mutants-allowlist.txt` with a written reason. Both failure directions were exercised: removing one allowlist entry exits 1 naming the mutant, and a scope that matches no file exits non-zero rather than passing cheerfully. The allowlist is a **dated baseline of 106 pre-existing survivors**, not an approval — it buys the property that a *new* survivor turns CI red while the existing debt stays counted and visible

### Changed

### Fixed

- **The translation memory cached English as the zh-Hans translation, permanently** (`Audiobook-Manager-xiy`): 70 rows in `string_translations` held `translation == source`, written during the April 2026 DeepL outages before `09z` made short responses raise. Because a cache hit is never retried, those books showed English in Chinese locale forever — and deleting the `audiobook_translations` rows did **not** help, because the TM re-served the same English on the very next request. That is what made this invisible: the obvious repair looked like it had worked while changing nothing. `_merge_translations_into_output()` now refuses to cache any pair whose translation equals its source: a genuine identity result (a bare number, a coined title) is indistinguishable from a degraded pass-through, and the cost of not caching one is a re-translation of a short string, while the cost of caching one wrongly is permanent. Production repaired: the 70 poisoned entries were purged and the 24 affected books re-requested through the live endpoint — 22 now carry real Chinese (`Three Mile Island | Fight or Flight` → `三英里岛 | 战斗或逃跑`), and the 2 that remain identical (`Bossypants`, `14`) were confirmed as legitimate identity translations by a working DeepL with zero failures

## [8.4.3.5] - 2026-08-27

### Fixed

- **A glossary DeepL will not accept degraded every translation to English, permanently and silently** (`Audiobook-Manager-2s6` follow-up): `GlossaryManager.ensure()` returns its cached glossary id whenever the YAML source hash matches — it never asks DeepL whether that glossary still exists. The id stored in `deepl_quota` had been minted under the superseded DeepL account, so the Pro account rejected every translate carrying it with **HTTP 404**, and the degradation path wrote the untranslated English source into `audiobook_translations` tagged `translator='deepl'` — indistinguishable from a real translation and never retried. `_call_deepl_api()` now treats a 404 carrying a `glossary_id` as a rejected glossary: it discards the cached id (in memory and in the DB, so `ensure()` mints a fresh one against the current account) and retries once without it. The retry carries no glossary, so the branch cannot recur, and a 404 with no glossary attached still degrades honestly.

  This was a regression introduced in 8.4.3.4 and caught by verifying the deployment rather than trusting it. Giving all six translator sites a `db_path` gave them quota trackers — and `_resolve_glossary()` returns `None` when there is no tracker, so those paths had never sent a glossary before. Wiring the tracker activated a stale id that had been sitting in the database since the account migration. Production was repaired by clearing the cached id (translation verified restored end-to-end) and the two false English rows written during the window were deleted.

## [8.4.3.4] - 2026-08-27

### Fixed

- **Six of seven `DeepLTranslator` sites had no quota tracker at all** (`Audiobook-Manager-2s6`, follow-up): wiring the usage reconcile into `check_before_translate()` in 8.4.3.3 was necessary but not sufficient — production's `last_api_check` stayed NULL through a real, verified translation. `DeepLTranslator` only builds a `QuotaTracker` when given a `db_path`, and only `translations.py:1044` passed one. Everywhere else `self._tracker` was `None`, so `_precheck_tracker()` quietly did nothing — disabling not just the new reconcile but the **pre-existing 99% hard-limit gate**, on the paths the library UI and the subtitle pipeline actually use. All six now pass a `db_path`: the four in `translations.py` from the module's `_db_path`, and the two in `localization/pipeline.py` from a new `QUOTA_DB_PATH` in `localization/config.py`, which imports the canonical `DATABASE_PATH` rather than re-resolving it. A source guard in `test_source_guards.py` fails the build if a new construction site omits `db_path`; an explicit `db_path=None` remains allowed as the documented test bypass, but must now be written down rather than defaulted into.

  Found by verifying the 8.4.3.3 deployment against production instead of trusting it: a real endpoint call translated a fresh title (`《童年的终结》`) while `last_api_check` stayed NULL — the unit tests proved the tracker reconciles, but nothing proved the application ever built a tracker.

## [8.4.3.3] - 2026-08-27

### Changed

- **`.tarball-name` now matches what the release workflow actually publishes** (`Audiobook-Manager-zgq`): the override said `audiobooks` while `create-release.sh` hardcodes `audiobook-manager-${version}`, so following the documented local release procedure attached a second, differently-named tarball of the same tag and the duplicates had to be deleted by hand. Aligned to the workflow, since that is what runs unattended on every tag

### Fixed

- **`ruff format` was rewriting source into Python 3.14-only syntax while CI tests 3.12 and 3.13**: `pyproject.toml` set `target-version = "py314"`, which licenses ruff to emit any syntax legal on 3.14 — including stripping the parentheses from `except (A, B):` per PEP 758. That form is a **SyntaxError on 3.12/3.13**, so a formatted file imports cleanly on the dev machine and fails to parse on two of the three matrix entries in `.github/workflows/ci.yml`. Caught in this cycle when formatting a new helper produced `except ValueError, TypeError:` and the existing `test_no_py2_except_comma` guard fired. `target-version` is now `py312` — the **oldest** interpreter CI runs — with a comment saying to raise it only when the matrix floor rises. The guard's own docstring was rewritten: its stated rationale (pre-3.14 `except A as B:` shadowing) no longer applies, and describing the real failure — a CI-only break invisible locally — is what makes the guard actionable

- **`deepl_quota.refresh_from_api()` had no caller — the quota row was never reconciled** (`Audiobook-Manager-2s6`): the routine existed, was tested, and was invoked from nowhere outside its own tests, so `last_api_check` had been NULL since the table was created in April and `chars_used` was a purely local tally that drifts from DeepL's own counter (which resets each billing period). `check_before_translate()` — the gate that blocks translation at 99% — was deciding on a number nobody had ever verified against the vendor. It now calls a new `_reconcile_if_stale()` first: at most hourly, only when credentials are configured, throttled to one attempt per five minutes so a failing usage endpoint is not retried on every call, and failing open with a WARNING because a usage-endpoint outage must never block translation

- **`import_to_db._cleanup_orphaned_covers()` would delete an entire cover library when mispointed** (`Audiobook-Manager-d40`): the routine `unlink()`s every file in `COVER_DIR` the database does not reference. With a temp test database that is *every cover*, and the suite resolved `COVER_DIR` from the ambient environment — so running it from a directory where config fell back to production defaults attempted to delete the real library's cover art, stopped only by filesystem permissions that would not apply under the documented `sudo -u audiobooks pytest` invocation. Two guards now: the routine **refuses** a sweep that would remove every file present or that finds no referenced covers at all, printing what it declined to do; and `library/tests/conftest.py` pins `COVER_DIR`, `AUDIOBOOKS_COVERS`, `AUDIOBOOKS_LIBRARY` and `AUDIOBOOKS_DATA` into a per-run temp tree at module scope — a fixture would be too late, since `config.py` resolves them at import

- **`scripts/regenerate-doc-pdfs.sh` printed `ok` when pandoc failed** (`Audiobook-Manager-p1k`): pass/fail was derived solely from grepping stderr for `Missing character`, and `set -uo pipefail` without `-e` meant the assignment always succeeded, so pandoc missing, xelatex crashing, a missing `pandoc-header.tex`, a LaTeX error or OOM all reported success with no PDF on disk — a drift detector that failed silently on every failure except the one it grepped for. It now checks `PIPESTATUS[0]` and asserts the PDF exists and is non-empty. A pre-existing unguarded `cd` (SC2164) in the same script, the same bug class, was fixed alongside

### Security

- **Stale DeepL credential material removed from every host and VM location** (`Audiobook-Manager-a0s`, `Audiobook-Manager-8x4`): config backups on the dev and QA VMs (`/etc/audiobooks/*.bak*`) and on the host (`/root/audiobooks-conf-backups/`) carried an uncommented `AUDIOBOOKS_DEEPL_API_KEY` assignment holding a superseded key — neither the current Pro key nor the free-tier key expunged earlier. All were deleted. Verified by enumerating every DeepL assignment across host and both VMs and comparing each to the current Pro key by identity, with a positive control proving the search could still find a planted copy: host now has exactly one assignment (the Pro key) and the VMs have none

## [8.4.3.2] - 2026-08-27

### Fixed

- **DeepL `strict=True` did not fire on a short or empty `translations` array** (`Audiobook-Manager-09z`, found by cloud review of PR #150): the strict-mode guarantee rested on the single predicate `if translations is None:`, but `_call_deepl_api()` returns `None` only on `requests.RequestException` — its success path is `[t["text"] for t in result.get("translations", [])]`, so an HTTP 200 carrying a missing, empty, or truncated array yields `[]` or a short list. `_merge_translations_into_output()` then `zip()`ped past the shortfall and `_fill_misses_with_source()` wrote the **English source** into the gaps, with `degraded=False` and no exception — so the two callers that persist results (`localization/pipeline.py` VTT writers, `localization/metadata/lookup.py`) would write English into a `.zh-Hans.vtt` as though it were translated. The gate is now `if translations is None or len(translations) != len(misses):`, and `_last_error` names the shortfall (`short response: 0 translation(s) for 1 input(s)`) instead of reporting `unknown error`. Five regression tests added to `test_deepl_degradation.py`; verified by reverting the predicate and watching four of them fail

- **Five mail sites substituted a `@localhost` sender for missing configuration** (`Audiobook-Manager-9nu`): `auth_email.py`, `inbox_cli.py`, `audit.py`, `translation_monitor/notify.py` and `scripts/email-report.py` each defaulted `SMTP_FROM` to `noreply@localhost` (the last to `audiobooks@localhost`, which is why a search for the first literal found only four). The relay selects its upstream credential by envelope sender, so an unmapped identity is rejected upstream at `MAIL FROM` with `530` **after** local submission already returned `250 OK` — a hard bounce (`dsn=5.0.0`, no queue, no retry) the application never sees, and whose own bounce notification is undeliverable because `localhost` is not in `mydestination`. All five now resolve through the new `common_utils.mail_identity.resolve_sender()`, which refuses an empty, non-address, or `@localhost` value; callers log the refusal and decline to send, and `scripts/email-report.py` exits non-zero rather than ending a run reporting success having sent nothing. A source guard in `test_source_guards.py` fails the build if any non-test file reintroduces the pattern

- **`docs/EMAIL-SETUP.md` documented three already-fixed send sites as a "Known defect"** (`Audiobook-Manager-t0a`, found by cloud review of PR #150): the TL;DR and a fenced warning box told operators to treat admin alerts and admin replies as "non-functional on the relay path", citing `auth_email.py:182`, `:213` and `inbox_cli.py:181` — line numbers that no longer point at `starttls()` calls at all, because v8.4.3 shipped the guard at `auth_email.py:190`, `:225` and `inbox_cli.py:188`. The box is now past-tense and version-stamped, and a new **Sender identity is required** section documents the `SMTP_FROM` contract. `etc/audiobooks.conf.example` promotes `SMTP_FROM` from a commented-out suggestion to a required setting, and `docs/TROUBLESHOOTING.md` names the new refusal message so it is searchable

## [8.4.3.1] - 2026-08-26

### Fixed

- **The operator-intent mechanism shipped in 8.4.3 did not actually keep a unit down** (`Audiobook-Manager-vrc`): it called `systemctl disable`, which only removes the boot-time `WantedBy` symlink. `audiobook.target` declares the three translation units with `Wants=` and `upgrade.sh` starts that target, so a *disabled* unit is still **started**. Measured on the 8.4.3 deploy itself: all three came back `enabled=disabled active=active`. A second attempt using `systemctl mask` also failed, and failed silently — masking wants to symlink `${SYSTEMD_DIR}/<unit>` to `/dev/null`, but these units *are* real files at exactly that path, so the command exits 0 and changes nothing. `_enable_unit_smart` (both the `upgrade.sh` original and the `install.sh` copy) now writes a `zz-operator-disabled.conf` drop-in containing an unsatisfiable `ConditionPathExists=`, which systemd evaluates on **every** start attempt including a `Wants=` pull, and reports in `systemctl status`. Removing the entry from `disabled-units` deletes the drop-in, so the list stays two-way. Verified by starting `audiobook.target` — the exact action that reverted it twice — and confirming all three stay `inactive` with `Condition: start condition unmet`
- **The 8.4.3 guard test asserted the wrong thing**: it checked only that `_enable_unit_smart` *consults* `disabled-units`, which the broken `disable`-only version did. It now asserts the mechanism — a drop-in with `ConditionPathExists`, and no reliance on `systemctl mask` — and is falsified against both failed approaches. The 8.4.3 verification was likewise invalid: it exercised a throwaway probe unit that nothing declared `Wants=`, so it passed while the real units would still have been started. A test that is not representative of the failing case proves nothing

## [8.4.3] - 2026-08-26

### Added

- **Operator intent is now recorded and honoured for unit enablement** (`Audiobook-Manager-vrc`): `install.sh` and `upgrade.sh` consult `${CONFIG_DIR}/disabled-units` inside `_enable_unit_smart` — the single choke point all three force-enable paths already funnelled through, so one guard covers the `Wants=` parse, the `standalone_units` array, and the unconditional belt-and-suspenders enable. A listed unit is not enabled, and is stopped and disabled if currently running, so writing a name into the file *is* the operation. **Corrected in 8.4.3.1** — `disable` alone does not prevent `audiobook.target` from starting a `Wants=` unit, so as shipped in 8.4.3 this did not keep the units down. Absence means "no opinion", so newly shipped units still enable normally on upgrade — the case a naive "skip anything disabled" rule would have broken. `systemctl is-enabled` cannot express intent (it reports `disabled` both for a unit the operator switched off and one never enabled), which is why intent is recorded rather than inferred
- **Corruption report is split by remedy** (`Audiobook-Manager-aw9`): `missing_audiobooks.csv` gains a `remedy` column (`re-download` | `regenerate`) appended as the 6th field, and the text report grows two sections with per-remedy counts. Classification comes from `is_canonical_audiobook_file()` in `scanner/utils/canonical.py`, which is already the union of the two exclusion predicates — so there is exactly one definition of "derived" in the tree rather than a second copy. Detection is deliberately unchanged: a zero-byte `translated/` artifact is still found, it is simply no longer labelled as something to fetch from Audible
- **Guard tests for three by-vigilance classes** in `library/tests/test_source_guards.py`: no bare `rglob()` over the library root outside the canonical iterator (with a stale-allowlist check so a removed walk cannot leave a live exemption); no `starttls()` outside a credential guard; and both copies of `_enable_unit_smart` honour the operator-intent list without using process substitution. Each was falsified by re-introducing the exact bug it exists to catch

### Changed

- **All four production Sources walks are recursive** (`Audiobook-Manager-0hb`): `metadata_utils.py` (×2), `scripts/backfill_enrichment.py` and `scripts/update_metadata_from_source.py` now use `iter_source_files()` instead of non-recursive `glob()`. Sources is flat today so all five walks agreed by accident; the day anything nests, the checksummer and conversion counter would have seen files that ASIN extraction and enrichment silently could not — books that appear to exist and have checksums but never get metadata, with no error anywhere. The divergent `*.voucher` vs `*.aaxc` pattern sets were **preserved, not harmonised**, and each carries a comment marking the difference deliberate
- **The filesystem reconciler guards the one real credential instead of four empty stubs** (`Audiobook-Manager-ac2`, `-nsz`): `OPTIONAL_CREDENTIAL_FILES` dropped `smtp-pass`, `deepl-api-key`, `runpod-api-key` and `cloudflare-purge-token` — all zero-byte placeholders, all obsolete now that mail submits credential-less, RunPod is decommissioned, the DeepL key is inline and the Cloudflare token is derived to `/run/audiobooks/` — and gained `auth.key`, which is a real 65-byte credential referenced by four code paths and was tracked by nothing
- **`create_priority_list.py` filters on remedy** (`Audiobook-Manager-aw9`): it wrote "PRIORITY: ACTUAL AUDIOBOOKS NEEDING RE-DOWNLOAD" while filtering cover art only, so a zero-byte `translated/<book>.zh-Hans.opus` was listed as an audiobook to fetch from Audible — an instruction that cannot be carried out. Falls back to the old cover-only rule when the column is absent, so a CSV from an older scanner still parses
- **`install.sh` no longer plants a Cloudflare credential placeholder**: it created `cloudflare-api-token` pre-filled with commented `CF_GLOBAL_API_KEY` / `CF_AUTH_EMAIL` lines, inviting the operator to store a full-account credential for an endpoint needing only Zone > Cache Purge

### Fixed

- **Three mail paths sent nothing while reporting success** (`Audiobook-Manager-9nu`): `auth_email.py::_send_admin_alert`, `auth_email.py::_send_reply_email` and `inbox_cli.py`'s operator reply called `starttls()` unconditionally. The local relay does not advertise STARTTLS, so it raised `SMTPNotSupportedError`, the surrounding broad `except Exception` swallowed it logging only the exception CLASS, and `auth.py:881` discarded the returned `False`. Admin contact alerts, admin replies and `audiobook-inbox reply` were all silently dead. **A second, independent bug in two of the same functions**: `if not smtp_user: return False` — a precondition written for the credentialed transport, where `SMTP_USER` is now empty *by design*, so they returned before attempting anything and `_send_admin_alert` did not even log. Verified fixed by a real delivery: `status=sent, tls=secure`
- **`upgrade.sh` purged nothing on every upgrade** (`Audiobook-Manager-8s8`): `purge_cloudflare_cache()` still required `CF_GLOBAL_API_KEY` + `CF_AUTH_EMAIL` and sent `X-Auth-Key`. That key was revoked upstream and the function treats failure as non-fatal, so it printed a soft skip and purged nothing for as long as the key had been dead — while the API endpoint had already moved to the scoped token. Two purge pathways, two credentials, one dead. Migrated to `CF_TOKEN_CACHE_PURGE` with a Bearer header; verified live against the real zone
- **The reconciler reported permanent false mode drift** (`Audiobook-Manager-nsz`): it compared the manifest's `0600` against `stat -c %a`'s `600` as strings, so the check could never clear and `chmod` re-ran every pass, printing four identical warnings per deploy. Normalised via an octal round-trip, which also preserves setgid/sticky bits. A security check that fires on every deploy trains the operator to skim the drift section, which is exactly where a real permission regression would appear
- **Two tests were pinning bugs as expected behaviour** and are rewritten to assert the requirement: `test_send_email_no_smtp_user` and `test_smtp_not_configured_skips` both asserted `result is False` for a credential-less send. The second kept passing after the fix *for the wrong reason* — with no SMTP mock the test-suite firewall raises, the broad `except Exception` swallows it, and `False` comes back anyway
- **The test suite sent 28 real emails** and now cannot: `library/tests/conftest.py` carries an autouse fixture that makes a genuine SMTP connection impossible and fails loudly with an explanation. Defaulting `SMTP_HOST` to `localhost:25` is correct for production, but on a host running the relay it converted "the test fails to send" into "the test sends" — Postfix accepted 28 messages to fixture addresses and every one bounced `530` upstream, raising an operator alert per bounce. Nothing was delivered and no data left the box

### Removed

- **The legacy Cloudflare Global-API-Key path** (`Audiobook-Manager-8s8`): `_load_cf_credentials_from_file()`, `_resolve_cf_credentials()`, the `X-Auth-Key` / `X-Auth-Email` branch of `_resolve_cf_auth_headers()`, and `CF_TOKEN_FILE`. `_resolve_cf_auth_headers` is now four lines: scoped token → Bearer, or `None`. A missing or empty credential is a hard 503 rather than a silent downgrade to a full-account key
- **The `9.0-refactor-rnd` branch** (`Audiobook-Manager-bth`), deleted locally and on origin after confirming zero unique commits — it was 264 behind `main` and untouched since the day it was created. `origin/feat/v8.3.2-streaming-wiring` was likewise found fully merged and deleted. `origin` now carries `main` only
- **Four obsolete zero-byte credential stubs** from `/etc/audiobooks` and from the install manifest, each verified empty before deletion

### Security

- **A Global API Key is no longer an accepted credential anywhere in the purge path.** It grants full account access for an operation needing only Zone > Cache Purge, and this project's copy held a stale pre-rotation key for months because a hand-populated credential has no way to learn about a rotation (`Audiobook-Manager-e7x`). Both pathways now resolve only the scoped token
- **Log injection hardening carried forward**: `_safe_for_log()` removes CR/LF before the allowlist substitution, because CodeQL does not model a regex `sub()` as a sanitiser and the alerts reappeared against otherwise-correct code until the recognised form was used

## [8.4.2.5] - 2026-08-26

### Added

### Changed

- **Dev toolchain must match what CI resolves**: the project declares `ruff>=0.16.3` and CI resolved 0.16.4, but a local venv sitting on an older ruff reports a false green — `ruff format --check` passed locally on 0.15.14 and failed in CI on 0.16.4. Only re-formatting was needed, but the discrepancy is worth recording: a tracked config fixes *which rules* run, not *which version* runs

### Fixed

- **Refresh's hard reload only reloaded the iframe, leaving the shell stale** (`Audiobook-Manager-017`): the library UI runs inside the shell's `#content-frame`, so the `location.replace()` shipped in 8.4.2.4 navigated the frame and left the top document untouched — its 14 scripts (player, websocket, streaming-translate, version-poller, subtitles) kept running exactly the cached copies the button exists to evict. Verified against production before and after: previously the iframe URL gained `_cb` while the top URL did not and the shell document was never replaced; now the top URL gains `_cb`, the shell document IS replaced, all 14 shell scripts re-fetch, and a second run overwrites `_cb` rather than appending it. Guarded for a cross-origin ancestor and for the standalone case where `window.top === window`
- **The test suite sent 28 real emails** (`Audiobook-Manager-9nu`): before the relay migration the SMTP defaults pointed at a provider with a credential, so an unmocked send died at login and nothing left the host. Defaulting to `localhost:25` is correct for production but on a host running the local relay it converted "the test fails to send" into "the test sends" — Postfix accepted 28 messages addressed to fixture addresses (`magic@example.com`, `u@test.com`, `noreply@localhost`), forwarded them upstream, and every one bounced `530` because those envelope senders have no entry in the sender-dependent credential map, raising an operator alert per bounce. Nothing was delivered and no data left the box. `library/tests/conftest.py` now carries an autouse fixture making a real SMTP connection impossible and failing loudly with an explanation — per-test mocking is a rule that gets forgotten. The same run now emits zero postfix log lines

### Security

- **Log injection via `target_locale`** (CodeQL `py/log-injection`, alerts #537/#538 — introduced by the `Audiobook-Manager-64p` change in 8.4.2.4): the locale arrives from the API request and was interpolated raw into `logger.error()` and into the strict-mode `TranslationUnavailableError` message, so a caller could embed CR/LF and forge log entries. Both sites now pass through `_safe_for_log()`, which removes CR/LF and then strips anything outside `[A-Za-z0-9_.-]` and bounds the length — a legitimate locale (`zh-Hans`, `en`) is unaffected. The explicit `str.replace` of the newline characters is deliberate and not redundant: the allowlist substitution alone was already correct at runtime, but CodeQL does not model a regex `sub()` as a log-injection sanitiser, so the alerts reappeared as #539/#540 against the fixed code until the recognised form was used. Also adds the `import re` the helper needs, whose absence would have raised `NameError` on the very failure path the `64p` work exists to make visible

## [8.4.2.4] - 2026-08-26

### Added

- **Sampler failure can now be recorded at all** (`Audiobook-Manager-od0`): migration 024 documents the transition `pending -> running -> failed`, defines `sampler_jobs.error TEXT`, and `ALLOWED_EVENT_TYPES` already reserved `sampler_job_failed` — but no code ever wrote any of the three. All 1884 production rows had `error IS NULL`, not because nothing failed but because recording a failure was impossible. Adds `mark_sampler_job_failed()` in `library/translation_monitor/probe.py` as that missing terminal leg
- **Sampler staleness alert** (`Audiobook-Manager-od0`): `sampler_completion_age_days()` asks the database how long since any `sampler_jobs` row reached `complete`, and `scripts/translation-monitor-sampler.py` logs at `ERROR` past `STALE_COMPLETION_ALERT_DAYS` (3). The subsystem previously reported healthy for ~11 weeks while completing nothing, because `systemctl is-active` describes the timer, not the work

### Changed

- **All outbound mail now submits to the host's local relay instead of a provider directly** (`Audiobook-Manager-9nu`): `scripts/email-report.py` submitted straight to `smtp.resend.com:587`, negotiating its own STARTTLS, calling `login()` unconditionally, and holding a credential. It now defaults to `localhost:25` and negotiates TLS + AUTH only when `SMTP_USER` and `SMTP_PASS` are both set — matching the guard `auth_email.py`, `translation_monitor/notify.py`, `auth/audit.py`, and `auth/inbox_cli.py` already used. Its `SMTP_USER` default was also the truthy string `"resend"`, which would have made any `if user and password` guard fire even with no credential configured; it now defaults to empty. The other four senders needed no change. `systemd/audiobook-api-derive-secrets.conf.example` drops its `RESEND_KEY_LIBRARY` -> `/run/audiobooks/smtp-pass` derive line, which becomes dead machinery once no sender holds an SMTP password — and `derive-service-secret` fails closed on a missing variable, so a pointless derive is also a startup fragility. Deployments submitting directly to a provider keep working by setting `SMTP_HOST`/`SMTP_PORT`/`SMTP_USER`/`SMTP_PASS` explicitly
- **The library Refresh button now performs a real hard reload** (`Audiobook-Manager-017`): it cleared Cache Storage and purged the CDN, then reloaded data in place — which leaves the stale bundle running, since `caches.delete()` neither evicts the browser's HTTP cache nor re-evaluates the JS/CSS already executing. It now navigates with a changing `_cb` query parameter (`location.reload(true)` is deprecated and ignored by modern browsers). `searchParams.set()` overwrites any previous `_cb` rather than accumulating, and preserves existing params and the hash. Runs even when the CDN purge failed, so whatever is locally clearable still gets cleared
- **Sampler job resets are now bounded** (`Audiobook-Manager-od0`): `reset_stuck_sampler_jobs()` recycled `running -> pending` with no budget, so a job whose backend was gone cycled forever with its `updated_at` moving the whole time — indistinguishable from healthy progress. Past `SAMPLER_JOB_RESET_CAP` (3) the job is marked `failed`, recording how far it got and why

### Fixed

- **CDN cache purge was a zombie — `derive-service-secret` named a stale credential-store entry**: `systemd/audiobook-api-derive-secrets.conf.example` derived the store entry `CLOUDFLARE_PURGE_TOKEN`, which no longer holds a valid token; the operator's live scoped Zone > Cache Purge token is stored as `CF_TOKEN_CACHE_PURGE`. The drop-in therefore wrote a dead value to `/run/audiobooks/cloudflare-purge-token` at every service start, `_resolve_cf_auth_headers()` fell through to the legacy Global API Key, and that key had itself been revoked upstream — so `POST /api/system/purge-cache` could not have succeeded since the rotation. The plumbing was correct and verified; only the *value* was never exercised. Template now derives `CF_TOKEN_CACHE_PURGE`

- **DeepL failure was silent — a dead key returned English source text as though it were a translation** (`Audiobook-Manager-64p`): `_call_deepl_api()` caught `requests.RequestException`, logged, and returned `None`; `translate()` then filled every miss with the source text and returned a `list[str]` structurally identical to a successful translation. No exception, no flag, no distinguishable result, which is why the recent key outage was invisible. Adds `TranslationUnavailableError` and a `strict=` parameter: live and UI callers keep degrading gracefully, while callers that PERSIST results must be strict — `library/localization/pipeline.py` (both `.{locale}.vtt`-writing sites) and `library/localization/metadata/lookup.py` (which labels results `source="deepl"`), because English written into a Chinese subtitle file or a metadata row is unrecoverable once nothing downstream can tell it apart. Non-strict callers can still detect it via `degraded` / `degraded_texts` / `_last_error`. Failures now log at `ERROR`, and 401/403 gets a distinct message naming both key validity and the Free-vs-Pro endpoint rule, since a valid Free key sent to the Pro host also returns 403

### Security

- **Pinned two transitive dependencies carrying live advisories** (`library/requirements.txt`, `library/requirements-docker.txt`): `aiohttp>=3.14.3` — versions below it carry PYSEC-2026-2104 (arbitrary code execution via `CookieJar.load()` on untrusted input), PYSEC-2026-3546 (request smuggling through the WebSocket upgrade path), PYSEC-2026-3545 (out-of-bounds heap read in the C response parser) and eight further DoS/cookie-scope issues; and `msgpack>=1.2.1` — PYSEC-2026-3625 (out-of-bounds read / SEGV when an `Unpacker` is reused after a caught error). Neither is used directly; they arrive via `edge-tts` and `CacheControl` respectively, and both pins sit inside their parents' declared ranges (`aiohttp<4.0.0`, `msgpack<2.0.0`). `pip-audit` now reports no known vulnerabilities

## [8.4.2.3] - 2026-08-26

### Fixed

- **`upgrade.sh` no longer refuses a valid passwordless sudo**: `_require_sudo()` gated every privileged
  operation on `sudo -v`. With no controlling TTY the script's own `sudo` wrapper adds `-n`, making the probe
  `sudo -n -v` — and `-v` does not ask "can I run a command as root", it asks sudo to validate and refresh the
  invoking user's authentication timestamp, which modern sudo refuses non-interactively even under
  `NOPASSWD: ALL` because there is no password to cache. Measured: `sudo -n -v` returns
  `sudo: a password is required` (exit 1) on a host where `sudo -n true` succeeds and every privileged call in
  the script would have worked. The false negative aborted a production upgrade immediately after the backup
  step and printed guidance blaming the absent terminal, which is not the cause. Now probes with `sudo true`,
  the capability the script actually exercises — matching the remote deploy path, which has always probed
  correctly with `sudo -n true` over SSH and was therefore never affected (`Audiobook-Manager-4e1`)

## [8.4.2.2] - 2026-08-26

### Fixed

- **Version-pin README guard accepts every release kind**: `test_readme_latest_release_row_matches_version`
  located the README release table's top row by matching the literal string `Latest patch`, but that row is
  labelled by release *kind* — `Latest major`, `Latest minor`, `Latest patch` or `Latest tweak`. The guard
  therefore passed only for patch releases and failed v8.4.2.1, a tweak, on a README that was correct
  (`VERSION`, the table row and the tag link all agreed). It would have failed identically on the next minor
  or major release. Now matches on the `Latest <kind>` prefix; the assertion it exists to make — that the row
  names the current `VERSION` — is unchanged. This is the only difference from 8.4.2.1, whose shipped
  artifacts are functionally identical

## [8.4.2.1] - 2026-08-26

### Changed

- **Dependency floors advanced (18 Dependabot merges)**: `mypy>=2.3.1`, `ruff>=0.16.3`, `filelock>=3.32.3`,
  `platformdirs>=4.11.3`, `packaging>=26.3`, `greenlet>=3.5.5`, `librt>=0.15.0`, `marshmallow>=4.3.1`,
  `pytest-playwright>=0.9.0`, `gevent>=26.8.0`, `pyopenssl>=26.4.0`, `cbor2>=6.1.4`, `idna>=3.19`,
  `gunicorn>=26.1.0` across
  `library/requirements.txt`, `library/requirements-dev.txt` and `library/requirements-docker.txt`, plus
  `docker/setup-buildx-action` 4.2.0 → 4.3.0 in `.github/workflows/release.yml`. These merged between
  2026-08-11 and 2026-08-25 but were never released — this is the first tag to carry them

- **`SECURITY.md` GitHub settings section rewritten from aspiration to fact**: the "Recommended Settings"
  list claimed `main` required status checks to pass at a time when `required_status_checks.checks` was an
  empty array. It is now "Enforced Settings", enumerates the 12 required contexts by their exact job
  `name:` values, records that pull-request reviews are deliberately *not* required on a solo-maintainer
  repo, and states why the check list and the schedule triggers must not be removed

### Fixed

- **`mando` pin restored below radon's ceiling — `main` had been unbuildable for two weeks**: Dependabot
  raised `mando` from `>=0.7.1,<0.8` to `>=0.8.2,<0.9` (#132, 2026-08-11), but `radon 6.0.1` requires
  `mando>=0.6,<0.8`. Every `pip install -r library/requirements-dev.txt` since then died with
  `ERROR: ResolutionImpossible`, taking the `Type Checking`, `Dependency Vulnerabilities` and `Python
  Tests` jobs with it — fifteen consecutive red CI runs, all auto-merged anyway. The bump also
  contradicted the comment three lines above it, which already documented radon's ceiling. Restored
  `mando>=0.7.1,<0.8` and added an `ignore` rule for `mando >=0.8` in `.github/dependabot.yml` so the
  same pull request cannot be re-proposed; remove that rule only when radon relaxes its own constraint

- **Docker `jq` and `openssl` pins advanced to current Trixie security levels**: `Docker Build Check` failed
  with `jq : Depends: libjq1 (= 1.7.1-6+deb13u2) but 1.7.1-6+deb13u3 is to be installed`. This is a
  different failure shape from the previous pin drifts — the pinned version was not purged from the mirror,
  so there was no `Version not found`; instead `apt-get upgrade -y` advanced the *unpinned* `libjq1` to
  `deb13u3` while the pinned `jq=…u2` requires `libjq1` at exactly `…u2`. Bumped `jq` to `1.7.1-6+deb13u3`
  and `openssl` to `3.5.7-1~deb13u2` (also stale). Any pinned package whose unpinned shared library takes
  a security update fails this way — bump the pin rather than also pinning the library. Verified by
  building the apt layer against the digest in `FROM`: installs clean, `OpenSSL 3.5.7`, `jq-1.7`

### Security

- **Required status checks now gate merges into `main` (12 contexts, `strict: true`)**: branch protection
  had status checks *enabled with an empty context list*, so `gh pr merge --auto` in
  `.github/workflows/dependabot-auto-merge.yml` merged each Dependabot pull request the moment it was
  approved — regardless of CI. Sixteen commits reached `main` that way with CI red. `Python Tests
  (3.12/3.13/3.14)`, `Docker Build Check`, `ShellCheck`, `YAML Validation`, `ESLint (web-v2)`,
  `Ruff Linting`, `Type Checking`, `Security Scan (Bandit)`, `Dependency Vulnerabilities` and
  `security-scan` are now required. `enforce_admins` stays off so maintainer pushes and `/git-release`
  are unaffected; the `GITHUB_TOKEN` used by auto-merge has no such exemption

- **`main` is re-validated on a schedule, not only on push**: GitHub does not start workflow runs for
  pushes made with `GITHUB_TOKEN`, so `push: branches: [main]` in `ci.yml` and `security-checks.yml`
  never fired for an auto-merged dependency PR. The last CI run on `main` stayed pinned to the
  2026-08-06 release commit for 19 days while `main` could not resolve its own requirements — and
  nothing went red, because only CodeQL and Dependency Graph were running and both passed. Both
  workflows now also run daily at 05:00 UTC with `workflow_dispatch` for manual re-checks. In
  `security-checks.yml` the `Determine diff range` step selects a full-tree scan explicitly for
  `schedule`/`workflow_dispatch` events rather than arriving there by falling through the force-push
  branch

- **Pull-request review requirement removed from `main`**: `required_pull_request_reviews` was set with
  `required_approving_review_count: 0`, which approved nothing and emitted a
  `Bypassed rule violations` notice on every maintainer push. Merge safety is carried by the required
  status checks above

## [8.4.2.0] - 2026-08-05

### Added

- **Original Print Year sort (Open Library enrichment)**: new nullable `audiobooks.original_publish_year`
  column (migration `data-migrations/014_original_publish_year.sh`, idempotent, no in-upgrade backfill),
  an Open Library-backed `@register_post_insert` hook for new imports, and a resumable operator backfill
  CLI `library/scripts/original_print_year.py` (dry-run by default, 0.6s rate limit + politeness sleep,
  ISBN→edition→work chain with 0.85-similarity title fallback). Third sort dimension in the UI with
  query-time `COALESCE(original_publish_year, published_year)` fallback — real OL data stays
  distinguishable from fallback. Curated `zh-Hans` labels and `tutorial.js` updated

- **`derive-service-secret` integration (optional hardened credential setup)**: `audiobook-api.service`
  gains `RuntimeDirectory=audiobooks`, and a new drop-in template
  `systemd/audiobook-api-derive-secrets.conf.example` derives `CLOUDFLARE_PURGE_TOKEN` and the Resend
  key from the operator's canonical store into `/run/audiobooks/` at each service start. `install.sh` and
  `upgrade.sh` install the drop-in only when `/usr/bin/derive-service-secret` exists on the host — the
  app's own contract remains the `*_FILE` pointer pattern, so installs without the tool are unaffected.
  `docs/EMAIL-SETUP.md` documents the hardened setup

### Changed

- **Gunicorn proxy (Option B)**: `library/web-v2/proxy_server.py` refactored from
  `http.server.ThreadingHTTPServer` into a WSGI app served by gunicorn gevent workers
  (`gunicorn_proxy.conf.py`, 2 workers, TLS 1.2 floor via `ssl_context` hook) — removes the
  single-process cold-start bottleneck behind transient post-upgrade 502s. WebSocket tunneling
  preserved via `gunicorn.socket` hijack (teardown by `shutdown(SHUT_RDWR)` so gunicorn's
  post-request write does not traceback); range requests, CORS, CRLF validation, and hop-by-hop
  filtering all preserved and covered by 135 proxy tests. `audiobook-proxy.service` ExecStart updated;
  the `audiobook-web` wrapper now finds the venv gunicorn itself

- **Canonical audiobook-file iteration + self-registering post-insert hooks**: five ad-hoc collectors
  (`scanner/add_new_audiobooks.py`, `scan_audiobooks.py`, `import_single.py`,
  `utilities_conversion.py`, `utilities_ops/hashing.py`) replaced by one iterator
  `library/scanner/utils/canonical.py::iter_canonical_audiobook_files` with uniform cover-art and
  `translated/` exclusions — closing a latent hole where `import_single.py` had NO `translated/`
  exclusion and a manual re-import could ingest chapter artifacts. Post-insert processing moved to a
  `@register_post_insert` registry (`library/scanner/post_insert.py`) with per-hook failure isolation

- **D-grade complexity refactors**: `scripts/sampler-reconcile.py::reconcile()` (CC 21→9) and
  `scripts/stream-translate-worker.py::process_segment()` (CC 22→9) decomposed into single-purpose
  helpers — behavior proven byte-identical by a branch-complete probe harness (empty diff on outputs,
  counters, and mock-call sequences); all operator-facing log strings preserved verbatim

- **`ruff format` is now a real CI gate**: the Ruff job in `python-security.yml` runs
  `format --check` alongside `check` (same SHA-pinned action and `version-file` pin), after
  reformatting the 17 files that had drifted — ruff 0.16+ natively formats Python code blocks
  embedded in Markdown, so docs are covered by the same gate

- **mypy `check_untyped_defs` enabled repo-wide**: 78 errors across 22 files cleared — 64 real type
  fixes, 14 precise `# type: ignore[code]` comments, zero new per-module overrides —
  `mypy . --ignore-missing-imports` now reports `Success: no issues found in 401 source files` with
  the flag on, and the blocking Type Checking CI job stays green

- **Credential stub list single-sourced**: `install.sh` and `upgrade.sh` no longer carry hardcoded
  copies of the optional-credential stub list — both derive it from `OPTIONAL_CREDENTIAL_FILES` in
  `scripts/install-manifest.sh` (the one remaining definition site), with a missing-manifest guard
  that warns instead of silently no-oping

- **Dependency floors raised via Dependabot**: `cryptography>=50.0.0` and `filelock>=3.32.2`
  (`library/requirements.txt` + `requirements-docker.txt`), `ruff>=0.16.1`
  (`requirements-dev.txt`), and `docker/login-action` 4.5.1→4.6.0 in the release workflow —
  PRs #128, #129, #130, #131. The stale inline comment on the `cryptography` line (still
  describing 49.0.0 as current) was corrected in both files

- **CI apt packages are cached and no longer pull recommends**: the `Install system dependencies`
  step in `.github/workflows/ci.yml` now restores its `.deb` archives from `actions/cache` and
  installs with `--no-install-recommends`, cutting the package set from 306 to 207. The package
  list moved to `.github/apt-packages.txt`, which doubles as the `hashFiles()` cache key so the
  list and the key cannot drift apart. Previously every matrix leg re-fetched ~95 MB from
  `azure.archive.ubuntu.com` on every run — when that mirror degraded to 34.4 kB/s the 3.13 leg
  spent 46m16s in a single step and a ~4 minute job took 50m32s. `ffmpeg` and `libsqlcipher-dev`
  are both retained: three tests in `test_streaming_tts_consolidation.py` invoke the real `ffmpeg`
  binary, and removing it would be worse than those failures — `FileNotFoundError` subclasses
  `OSError`, and 8 of the 9 production call sites catch `OSError` or bare `Exception`, so the
  remaining paths would silently take their error branch while CI stayed green

### Fixed

- **"Remember me" sessions now honor the browser's 400-day cookie clamp with rolling renewal**: the
  advertised 10-year lifetime was unachievable (browsers clamp cookies to 400 days per RFC 6265bis,
  measured from login, and nothing ever re-issued the cookie; server-side persistent sessions never
  expired at all). `SESSION_DURATION_REMEMBER` is now an honest 400 days, an `after_app_request` hook
  renews the cookie (same token — rotation would race concurrent tabs) when remaining life drops below
  200 days, and the server enforces the same `expires_at` horizon on `get_current_user()`,
  `/auth/session/restore`, and `cleanup_stale()`. Renewal flows through `set_session_cookie`, so the
  `_SAFE_SESSION_TOKEN_RE` validation is preserved. Also fixes a bug found in passing:
  `Session.touch()` wrote `T`-separator timestamps that compared lexicographically after
  space-separator thresholds, letting touched-then-idle sessions escape same-day cleanup

- **`test_auth_performance.py` no longer flakes on loaded runners**: all 10 wall-clock assertions
  rebuilt on robust strategies (medians for repeatable operations, `time.process_time()` for the
  CPU-bound hash test, best-of-5 for intrinsic-cost measurement) — each still fails on its guarded
  pathology; proven with 5 consecutive green runs under full 24-core CPU saturation

- **15 tests no longer fail under partial `-k` selection**: all traced to one mechanism —
  `_init_once` binds `utilities_db`/`utilities_system` module globals to whichever `create_app()`
  runs first in the process. A self-cleaning `utilities_globals` fixture pins them to the session
  app (production-side cleanup tracked separately)

- **`upgrade.sh::create_backup` no longer swallows `cp` failures**: a failed backup now removes the
  partial backup directory (so it cannot rotate a good backup out of the keep-5 window) and aborts
  the upgrade before services stop; retention-cleanup failures warn instead of failing silently

- **`upgrade.sh` works in non-TTY contexts**: a transparent `sudo()` wrapper injects `-n` whenever no
  controlling terminal exists, so all ~60 privileged calls fail fast with an actionable message
  (interactive / `ssh -t` / NOPASSWD / web-upgrade helper) instead of dying on "a terminal is
  required" behind `2>/dev/null`; remote upgrades preflight `sudo -n true` over SSH

- **Restored the deleted `[8.4.0.0]` changelog section**: commit `e9601144` (the 8.4.0.1
  version bump) accidentally deleted the entire ~38-line `## [8.4.0.0] - 2026-05-16` entry,
  leaving its comparison link orphaned (markdownlint MD053) and a published release with no
  changelog. Recovered verbatim from `git show v8.4.0.0:CHANGELOG.md`

- **Latent mypy failure in `test_player_navigation_persistence.py`**: the selenium
  import-fallback lines `By = None` and `WebDriverWait = None` carried
  `# type: ignore[assignment]`, but assigning `None` to a class also emits `misc` — invisible
  in CI only because selenium is absent there and `--ignore-missing-imports` degrades `By` to
  `Any`. Now `[assignment,misc]`, matching the playwright fallback on line 64

- **Leaked database and HTTP connections in long-lived workers**: five `maintenance_tasks`
  connected to SQLite outside `try/finally` under a bare `except Exception: return`, leaking the
  handle and file lock on any failure inside a persistent API worker; `translation_monitor.db`'s
  `connect()` was used with a `with` block, but `sqlite3`'s `__exit__` only ends the transaction and
  leaves the connection open, so both monitor scripts leaked one connection per timer tick; six
  enrichment/GPU/purge paths never closed their `HTTPError` objects. All now use
  `contextlib.closing()` or a proper `connection()` context manager — the full suite runs clean
  under `-W error::ResourceWarning` (was 21 warnings)

- **Version pins and dependency floors resynced with durable guards**: `docker-compose.yml` (what
  `docker compose up` actually pulls) was six releases stale and `install-manifest.json` eight — the
  manifest drift a recurrence of a previously-fixed incident. Both corrected to `8.4.2.0`, and a new
  `test_version_pin_consistency.py` asserts compose/manifest/`Dockerfile`/README all equal `VERSION`
  so the test is the durable fix. `requirements-dev.txt` now declares `radon` explicitly (it was
  installed-but-undeclared, silently forcing `mando` below the file's own floor) and caps `mando`
  to `>=0.7.1,<0.8` to match radon; migration `014` gained its missing executable bit

- **Installed `install-manifest.json` now tracks `VERSION` on every deploy**: neither `install.sh`
  nor `upgrade.sh` had ever copied the manifest to the target, so its `version` field froze at
  first-install (production read `6.6.2.6` while running `8.4.0.3`). Both scripts now ship it
  alongside `VERSION`, and `test_version_pin_consistency.py` asserts they do — closing the loop
  between the repo guard and the deployed artifact

- **Mover-imported books get their `sha256_hash` at ingest**: `import_single` (the mover doorway)
  ran its own hardcoded post-insert hook list that omitted hash generation, so books imported that
  way were inserted with `sha256_hash` NULL while scanner-imported books were hashed. `import_single`
  now runs the shared `post_insert` registry through both doorways; the one legitimate difference
  (verbose enrichment) is preserved via a `quiet` context variable

- **Utilities endpoints resolve their paths per-request**: `utilities_db`/`utilities_system` bound
  `_project_root`/`_db_path` to whichever `create_app()` ran first in the process, so a second app
  in the same process served the first app's paths and database. Endpoints now read
  `current_app.config` per request — single-app production behavior is unchanged, and the
  multi-app case (tests, any future embedding) is now correct

### Security

- **Static file server no longer exposes dotfiles or source**: `proxy_server.py::_serve_static`
  served any file resolving inside the web root, so `.claude-session-ring.jsonl` (a raw session
  transcript deposited by `upgrade.sh`'s rsync, which excluded `.claude` the directory but not
  `.claude*` files) was fetchable over HTTPS, along with `*.py`, `*.conf.py`, `node_modules/`, and
  `package*.json`. The server now refuses dotfiles and those patterns at any depth (404), and
  `upgrade.sh` gained a canonical `_NEVER_SHIP_EXCLUDES` set (`.claude*`, `SESSION_RECORD*`,
  `.test-sandbox`, `.snapshots`) applied at every rsync site — verified by a real rsync, since a
  string comparison cannot distinguish `.claude` from `.claude*`

- **Reverse-proxy trust boundary**: the WSGI proxy forwarded client-supplied `X-Forwarded-For`
  verbatim and the API's `@localhost_only`/`@admin_or_localhost` decorators read its left-most
  entry — so `X-Forwarded-For: 127.0.0.1` from anywhere on the network passed the localhost gate
  (inert on this host, since every proxied request already presents as loopback). The proxy now
  re-authors `X-Forwarded-For`/`X-Real-IP`/`X-Forwarded-Proto`/`Host` from the real socket peer and
  strips client values; the decorators trust a forwarded address only when the socket peer is
  loopback (exactly one hop — our proxy), via the new `common.is_loopback_address()`

- **Logout no longer silently re-issues the session cookie**: the `after_app_request` renewal hook
  added earlier this release fired on the logout response and, seeing a persistent session with a
  `NULL` `expires_at`, appended a second `Set-Cookie` re-issuing a 400-day token after logout had
  just cleared it. `Session.invalidate()` now flags the row so the hook skips it, and
  `create_for_user()` writes `expires_at` at creation (also closing the related "persistent sessions
  with `NULL` horizon never expire" gap)

- **Auth endpoints are now rate-limited**: a per-`(client address, username)` sliding-window limiter
  (`rate_limit.py`) locks out `login`, `webauthn/complete`, and `backup-code` after repeated
  failures, closing unbounded brute-forcing of the 6-digit TOTP space. Worker-local by design and
  documented as such (`audiobook-api` runs a single gunicorn worker, so the window is effectively
  global today)

- **Hardcoded TOTP seeds removed from tests**: three functional base32 seeds for `testadmin` lived
  as default values in public test files. They now come from an env-gated helper with no default
  (clean skip when unset). The seeds remain in git history and cannot be scrubbed from a published
  repo — any VM still provisioned with them must re-seed `testadmin`

- **Compensating control for the global bandit `B608` skip**: because `.bandit` skips `B608`
  project-wide, new interpolated-SQL f-strings could never be flagged — and a new AST guard
  (`test_source_guards.py`) found 7 real unannotated sites the skip had hidden. All 7 were audited
  safe and annotated; the guard now fails CI on any new interpolated SQL lacking `# nosec B608`

- **Backup databases hardened and info-leak surfaces closed**: `upgrade.sh::create_backup` now
  `chmod 640` all backup `*.db`/`-wal`/`-shm` (was inheriting `0644` via `cp -a`); the proxy no
  longer returns `str(e)` in 500/503 bodies, suppresses its `Server:` header, and sets an explicit
  upstream `Host`; installer/upgrade cert-permission passes now normalize `server.crt` to `0644`

- **Credential scan covers the full push range**: the `Check for hardcoded credentials` step in
  `security-checks.yml` scanned only `HEAD~1`, missing earlier commits in a multi-commit push — now
  scans `github.event.before..after` (empty-tree fallback for initial/force pushes, three-dot
  base...head on PRs), proven against a simulated leak in the middle commit of a 3-commit push. The
  `Check for dangerous logging` step in the same file had the identical bug and got the same fix

- **Dependabot cooldown**: all three ecosystems in `dependabot.yml` now carry
  `cooldown: default-days: 7`, so a malicious same-day package release can no longer ride the
  auto-merge pipeline to `main` within hours of publication

- **`security-autofix.yml` scoped and unmasked**: `git add -A` replaced with the exact
  `library/requirements*.txt` set it audits, the error-swallowing `2>/dev/null || true` removed, and
  the commit gated on an actual diff

- **11 bandit `B110` try/except/pass sites audited per-site**: 9 confirmed best-effort cleanup and
  justified with `# nosec B110` + rationale; 2 now log instead of passing silently — including the
  whisper-server dead-man's SIGKILL escalation, where a silent failure could leave a GPU container
  running (and billing) indefinitely

- **CI security gates can now actually fail**: the `bandit` job in `python-security.yml` was
  masked three times over (`|| true`, `|| echo "::warning::"`, `continue-on-error: true`) and
  `pip-audit` twice — neither could report failure regardless of findings. Worse, the tuned
  `.bandit` config (audited per-rule skips from 2026-04-17) was gitignored, so CI checkouts
  scanned with zero suppressions and the masked run had been erroring/failing invisibly the
  whole time. `.bandit` is now tracked (project contract per the "does CI read this file?"
  test in the gitignore policy), the bandit job runs an all-severities report artifact plus a
  gating `-ll` (MEDIUM+) pass, and `pip-audit` audits all three requirement files ungated.
  The 11 remaining LOW `B110` findings are tracked for per-site audit; `pyproject.toml`'s
  false claim that CI enforces `ruff format` was corrected (gate decision also tracked)

## [8.4.1.0] - 2026-08-03

### Added

- **Scoped Cloudflare API token support for CDN cache purge**: `POST /api/system/purge-cache` now
  authenticates with `Authorization: Bearer` using a token scoped to `Zone > Cache Purge`, resolved
  through the shared `resolve_secret()` helper so either `CLOUDFLARE_PURGE_TOKEN` or a
  `CLOUDFLARE_PURGE_TOKEN_FILE` pointer works. A `0600 audiobooks:audiobooks` stub is created at
  `/etc/audiobooks/cloudflare-purge-token` by `install.sh` and `upgrade.sh`, and registered in
  `OPTIONAL_CREDENTIAL_FILES` so `reconcile-filesystem.sh` enforces its ownership and mode. The
  legacy `CF_GLOBAL_API_KEY` + `CF_AUTH_EMAIL` path still works as a fallback so existing installs
  keep purging across the upgrade, but it now emits a deprecation warning — a Global API Key grants
  full account access and cannot be restricted to one zone, which is far broader than this endpoint
  needs

- **`concurrency:` groups on all six GitHub Actions workflows**: every workflow now declares
  `group: ci-${{ github.workflow }}-${{ github.ref }}`, so rapid pushes no longer run overlapping
  pipelines where the slowest — not the newest — reports last. `ci.yml`, `python-security.yml` and
  `security-checks.yml` set `cancel-in-progress: true` (read-only jobs, superseded runs are waste);
  `release.yml`, `dependabot-auto-merge.yml` and `security-autofix.yml` deliberately set
  `cancel-in-progress: false` — those three publish, merge, or commit, and a cancelled half-finished
  mutation is worse than a queued run
- **Python test matrix in `ci.yml`**: the `python-tests` job now runs across `3.12`, `3.13` and `3.14`
  with `fail-fast: false`, so one failing interpreter cannot mask the others. Previously CI pinned a
  single version (`3.14`) while the docs claimed `3.12+` — the support claim was never proven.
  Codecov upload is gated to the `3.14` leg so the three identical runs don't fight over one report

### Changed

- **Python version claims harmonized to `3.12+` across the docs**: `docs/ARCHITECTURE.md` said
  `3.11+` and the `install.sh` dependency-check label said `3.13+`, while `README.md`,
  `library/INSTALL.md` and `docs/MULTI-LANGUAGE-SETUP.md` said `3.12+` — three different floors for
  one project. All now read `3.12+` (3.14 recommended), which is exactly what the new CI matrix
  proves. The matrix covers the interpreter each target distro ships: `3.12` (Ubuntu 24.04 LTS),
  `3.13` (Debian 13), `3.14` (Fedora/CachyOS and the `Dockerfile` base image)
- **`pyproject.toml` is now tracked in git**: it was gitignored as a "local tool config", but it
  carries the ruff lint contract CI enforces — `select = ["E", "F", "W"]`, `ignore = ["E501"]`,
  the `library/tests/**` per-file-ignores, `line-length = 100` — plus the documented rationale for
  making `ruff format` canonical over Black (Black 26.3.1 was observed deleting trailing
  `# nosec`/`# nosemgrep` comments). Config that CI depends on is a project contract, not a
  machine-local preference. `.ruff.toml` stays ignored and is called out in `.gitignore` as a
  shadowing hazard, since it would take precedence over `[tool.ruff]`
- **mypy config consolidated into `pyproject.toml`**: settings were split between a gitignored
  `mypy.ini` and `[tool.mypy]`, and since `mypy.ini` outranks `pyproject.toml` in mypy's config
  search order, the two silently disagreed — `mypy.ini` won locally, CI saw neither. `mypy.ini` is
  removed; `ignore_missing_imports`, `namespace_packages`, the fuller `exclude` list and the
  `websocket` module override (the project ships a module that shadows the third-party package)
  now live in `pyproject.toml` as the single source
- **`Type Checking` is now a real CI gate**: the `mypy` job in `python-security.yml` swallowed
  failures twice over — `|| echo "::warning::"` masked the exit code and `continue-on-error: true`
  masked the remainder — so it could not fail regardless of what mypy found. Both removed; the job
  now runs `mypy . --ignore-missing-imports` and the tree checks clean
  (`Success: no issues found in 394 source files`)
- **Type Checking installs `library/requirements-dev.txt`**: replaces a bare `pip install mypy`,
  which pulled whatever version was newest instead of the `>=2.3.0` floor developers use, and left
  `pytest` and the `types-*` stubs uninstalled. Without `pytest` present, `--ignore-missing-imports`
  resolves `pytest` to `Any`, so `pytest.skip()` types as returning `Any` rather than `NoReturn` —
  mypy then believes flow continues past a `if x is None: pytest.skip()` guard and reports phantom
  `str | None` errors in test modules that are correct as written
  (`test_streaming_bilingual_panel.py:56`). CI's type environment now matches a developer's

### Fixed

- **Credential scanner failed the build on the bd issue export**: the `Check for hardcoded
  credentials` step in `security-checks.yml` grepped the entire diff, so any commit whose
  `.beads/issues.jsonl` prose mentioned a token alongside a long quoted string matched
  `(api.?key|password|token|secret).*=.*["'][a-zA-Z0-9]{16,}["']` and failed CI. The scan now
  excludes `.beads/` — generated issue data, where real credentials are already prohibited by
  policy — while every source path stays in scope. Reproduced the red build locally and confirmed
  the exclusion clears it. The step also only inspects `HEAD~1`, so on a multi-commit push the
  earlier commits are never scanned — tracked separately as a gap in the control itself
- **Ruff CI job linted with no configuration at all**: `pyproject.toml` was gitignored, so
  `astral-sh/ruff-action` checked out a tree with no ruff config and logged
  `Could not find pyproject.toml. Using latest version.` — CI then ran ruff's own default rule set
  instead of the project's, reporting **2097 errors** against a tree that is clean locally
  (`B018`, `RUF100`, `UP045`, `DTZ005`, `SIM117`, `S608` …). Tracking `pyproject.toml` fixes the
  rule set; a new `version-file: library/requirements-dev.txt` input fixes the second half — the
  action was installing whatever ruff was newest, so the 0.16.0 release turned `main` red on
  2026-07-27 with no repo change (green through 07-21, red for 9 consecutive runs)
- **Docker build failed on a stale `curl` apt pin**: `curl=8.14.1-2+deb13u3` was purged from the
  Trixie mirror after the `deb13u4` security update, so `apt-get install` failed with
  `E: Version '8.14.1-2+deb13u3' for 'curl' was not found` (exit 100) — the same drift the
  `Dockerfile` comment already records for `ffmpeg` 7.1.4→7.1.5. Pin bumped to `deb13u4`; the
  comment now carries a one-liner that re-captures every pin from the pinned base-image digest

### Security

- **`brace-expansion` bumped to `5.0.8`** in `library/web-v2/package-lock.json` — resolves
  CVE-2026-13149 (high, Dependabot alert #7), which affects `>= 3.0.0, < 5.0.7`. Transitive via
  `eslint@10.3.0 → minimatch@10.2.5`, dev-only (never shipped to the browser). Lockfile-only
  update with no lifecycle scripts executed; `npm ci` + `eslint` re-verified clean afterwards and
  `npm audit` reports `found 0 vulnerabilities`

## [8.4.0.3] - 2026-06-22

### Removed

- **`scripts/audiobook-purge-cache` removed from the repo**: the standalone Cloudflare CDN cache-purge CLI was operator-specific (generic installers may not use Cloudflare) and is no longer distributed or installed. Dropped its entries from `scripts/install-manifest.sh` and `install-manifest.json`. The in-app `POST /api/system/purge-cache` endpoint and its web-UI button are unchanged (they already gate on CF config). Operators who use Cloudflare keep a gate-free copy locally outside the repo

### Changed

- **`upgrade.sh::purge_cloudflare_cache()` now purges inline via `curl`**: removed the dependency on the deleted CLI script (and the `require_audiobooks_user` `sudo -u audiobooks` re-invoke it required). The function sources operator credentials from `SUDO_USER`'s `~/.config/api-keys.env` and resolves `CF_ZONE_ID` from `/etc/audiobooks/audiobooks.conf`; non-Cloudflare installs skip gracefully. Fixes the regression (introduced 4bd9917d) where the gate forced the purge onto the `audiobooks` account, which read a stale duplicate `api-keys.env` and failed with Cloudflare error `10000`

## [8.4.0.2] - 2026-06-22

### Changed

- **`zope.interface` floor raised to `>=8.5`** (was `>=8.4`) in `library/requirements-dev.txt` — incorporates Dependabot #69
- **`codecov/codecov-action` bumped to `v7.0.0`** (SHA-pinned `fb8b3582…`) in `.github/workflows/ci.yml` — incorporates Dependabot #80
- **Batch of Dependabot dependency-floor bumps** merged into this release (#65–#89) — `cbor2>=6.1.2`, `idna>=3.18`, `pyopenssl>=26.3.0`, `pyotp>=2.10.0`, `filelock>=3.29.4`, `gevent>=26.5.0`, `greenlet>=3.5.1`, `pytest>=9.1.0`, `pytest-asyncio>=1.4.0`, `ruff>=0.15.17`, `platformdirs>=4.10.0`, plus pinned GitHub Actions group bumps. See the `v8.4.0.1...v8.4.0.2` compare for the full per-package history

### Fixed

- **New-books marquee leaked translated chapters**: `/api/user/new-books` (the scrolling "newest books" ticker) queried the `audiobooks` table with no content filter, unlike the `/api/audiobooks` grid and `/api/audiobooks/grouped` endpoints — per-chapter translation artifacts (e.g. `Zoe's Tale: An Old Man's War Novel.ch021.zh-Hans`, stored under a `translated/` subdirectory) scrolled by as if each chapter were a separate new audiobook. These rows carry `content_type='Product'`, so `AUDIOBOOK_FILTER` alone does not exclude them — the decisive clause is `file_path NOT LIKE '%/translated/%'`. `get_new_books()` now applies both clauses to each query branch, importing the canonical `AUDIOBOOK_FILTER` from `audiobooks.py` rather than duplicating it. Regression test: `library/tests/test_user_state_api.py::TestNewBooksExcludesTranslatedChapters`
- **`requirements.txt` dependency conflict broke CI**: Dependabot #89 bumped `webauthn>=2.8.0`, which narrows its own dependency to `cbor2<6.0.0` — conflicting with the `cbor2>=6.1.2` pin held for CVE-2026-26209. `pip install -r library/requirements.txt` failed with `ResolutionImpossible`, reddening the `Python Security & Quality` workflow. Capped `webauthn>=2.7.1,<2.8.0` in `library/requirements.txt` and `library/requirements-docker.txt`, preserving the cbor2 CVE floor and matching the working production resolution (webauthn 2.7.1 + cbor2 6.1.2)
- **Docker build failed on stale apt version pins**: `Dockerfile`'s `apt-get upgrade -y` installs the latest Trixie point-release packages, but the subsequent `apt-get install` pinned older exact versions (`ffmpeg=7:7.1.3-0+deb13u1`, `openssl=3.5.6-1~deb13u1`) — making the install a downgrade, which apt refuses without `--allow-downgrades` (exit 100). Refreshed the pins to the current point-release versions (`ffmpeg=7:7.1.4-0+deb13u1`, `openssl=3.5.6-1~deb13u2`); verified with a full local `docker buildx build`

### Security

- **`cryptography` floor raised to `>=49.0.0`** (was `>=48.0.0`, CVE-2026-39892) in `library/requirements.txt` and `library/requirements-docker.txt` — incorporates Dependabot #87

## [8.4.0.1] - 2026-05-23

### Added

- **New audiobook-release sort options**: "Newest Released (Audio)" and "Oldest Released (Audio)" added to the sort dropdown, backed by `audiobooks.release_date`. Distinguishes the *audiobook's release date* from the *book's publication year* — previously the only date-of-publication sort used `published_year`, which conflated the two. New entries: `_SORT_MAPPINGS["release_date"] = "release_date"`, added to `_NULLABLE_SORTS` so missing dates sort to the end. UI options in `library/web-v2/index.html` with `data-i18n="sort.newestReleased"` / `sort.oldestReleased` and matching curated zh-Hans strings in `library/locales/zh-Hans.json`
- **Pointer-pattern secret resolution for SMTP, DeepL, RunPod credentials**: Operators can now store `SMTP_PASS`, `AUDIOBOOKS_DEEPL_API_KEY`, and `AUDIOBOOKS_RUNPOD_API_KEY` in separate 0600 files referenced by `*_FILE` env vars (e.g. `SMTP_PASS_FILE=/etc/audiobooks/smtp-pass`) instead of inline in `audiobooks.conf`. Mirrors the existing pattern used by `AUTH_KEY_FILE` and `CF_TOKEN_FILE`. Reader precedence: inline env var → `*_FILE` pointer → default. Backwards-compatible — existing inline values keep working unchanged
- **Library-wide secret resolver `library/common_utils/secret_resolver.py`**: New `resolve_secret(name, default)` helper used by `auth/audit.py`, `auth/inbox_cli.py`, `backend/api_modular/auth_email.py`, `localization/config.py`, `localization/gpu_health.py`, `translation_monitor/notify.py`, and `scripts/email-report.py`. Centralizes credential resolution logic — no more scattered `os.environ.get()` patterns for secrets. Lives in `library/common_utils/` (not `library/utils/`) to avoid shadowing the existing `library/scripts/utils/` namespace consumed by `from utils.openlibrary_client import …` patterns
- **Stub credential files at install time**: `install.sh` and `upgrade.sh` create empty 0600 `audiobooks:audiobooks` stubs at `/etc/audiobooks/smtp-pass`, `/etc/audiobooks/deepl-api-key`, and `/etc/audiobooks/runpod-api-key` (guarded by `[[ ! -f ]]`, never overwrites existing). Operators can `echo "secret" | sudo tee /etc/audiobooks/<name>` to populate
- **20 unit tests for the resolver** in `library/tests/test_secret_resolver.py` — 100% coverage of `secret_resolver.py`. Plus an integration test in `library/tests/test_audit.py::TestSendNotificationEmail::test_send_reads_password_from_smtp_pass_file` exercising the end-to-end SMTP path with `SMTP_PASS_FILE` instead of `SMTP_PASS`

### Changed

- **`Newest/Oldest Published` relabeled to `Newest/Oldest Published (Book)`** in `library/web-v2/index.html` + en/zh-Hans locales — clarifies that the sort uses the *book's* publication year (`audiobooks.published_year`), not the audiobook's release date. Paired with the new `Released (Audio)` options to make the two semantics explicit
- **`tutorial.js` sort-description updated** to mention both "book publication year" and "audiobook release date" so the in-app guided tour reflects the new option
- **`etc/audiobooks.conf.example`**: documents the new `*_FILE` keys with commented examples + precedence note. Adds a "Credential file alternatives" subsection covering the inline-vs-file alternatives for SMTP / DeepL / RunPod credentials
- **`docs/EMAIL-SETUP.md`**: new "Storing the API key in a separate file (`SMTP_PASS_FILE`)" subsection covering the 0600 stub workflow plus a symlink-to-user-credential-store example
- **`docs/ARCHITECTURE.md`**: new "Credential Resolution (v8.4.0.0+)" subsection under "Configuration Priority" documenting the resolver precedence, file-location convention, and cross-reference to the existing `AUTH_KEY_FILE` / `CF_TOKEN_FILE` patterns
- **`scripts/install-manifest.sh`**: declares the three new credential file paths in a new `OPTIONAL_CREDENTIAL_FILES` array so `reconcile-filesystem.sh` and audit tooling are aware of them. Format: `<path>|<owner>:<group>|<mode>|<env-var-name>`

### Fixed

- **Phase 10a VM audit — `scripts/batch-translate.py::_configure_env` bash-quoted value injection**: `_configure_env` read `/etc/audiobooks/audiobooks.conf` (format: `KEY="value"`) and called `os.environ.setdefault(key.strip(), val.strip())`. The `val.strip()` preserved the surrounding double-quotes, injecting `'"5001"'` as `AUDIOBOOKS_API_PORT`; downstream `config.py::int(get_config("AUDIOBOOKS_API_PORT"))` raised `ValueError: invalid literal for int() with base 10: '"5001"'`. Fixed by stripping quotes after whitespace: `cleaned = val.strip().strip('"').strip("'")`. Detected via `pytest` on the test VM under `<test-vm-name>` (pristine BTRFS restore + fresh `install.sh --system`) — contamination caused 77 failures across the full suite; production was unaffected since batch-translate is a standalone script run interactively, not via systemd
- **Phase 10a VM audit — repo-structure tests fail in deployed environments**: 15 test modules (e.g. `test_upgrade_behavioral.py`, `test_cachebust_automation.py`, `test_caddy_port_substitution.py`) open `upgrade.sh`, `install.sh`, `caddy/audiobooks.conf`, and `systemd/` from a project checkout. When `pytest` runs from `/opt/audiobooks/library/` after `install.sh`, none of those files exist and every test raises `FileNotFoundError`. Added `pytestmark = pytest.mark.requires_repo_source` to all 15 modules and an auto-skip gate in `conftest.py::pytest_collection_modifyitems` that skips the entire marker cohort when `PROJECT_ROOT / "upgrade.sh"` is absent — clean `SKIP` instead of `ERROR`
- **Phase 10a VM audit — `test_provider_agnostic.py` `FileNotFoundError` in deployed environment**: `test_install_sh_template_documents_runpod_stt_stubs` opened `REPO_ROOT / "install.sh"` which resolves to `/opt/audiobooks/install.sh` (not present). Fixed with `@pytest.mark.skipif(not (REPO_ROOT / "install.sh").exists(), reason="...")`. Also fixed `ModuleNotFoundError: No module named 'library'` for the 3 tests that used `from library.backend.api_modular import …` by adding `PROJECT_ROOT` to `sys.path` at the top of `conftest.py`
- **Phase 10a VM audit — `conftest.py` `sys.path` missing `PROJECT_ROOT`**: `pytest` run from `library/` had `LIBRARY_DIR` on `sys.path` but not the parent `PROJECT_ROOT`; imports of the form `from library.backend.api_modular …` failed with `ModuleNotFoundError`. Added `sys.path.insert(0, str(PROJECT_ROOT))` at conftest init

- **`library/backend/api_modular/auth_email.py::_get_email_config` return type precision**: bare `-> tuple` annotation caused Pyright to lose element types, which in turn made `admin_email = os.environ.get("ADMIN_EMAIL", smtp_from)` infer as `str | None` and triggered two `reportArgumentType` errors at the downstream `msg["To"] = admin_email` and `server.sendmail(..., admin_email, ...)` call sites (lines 178, 186). Tightened to `-> tuple[str, int, str, str, str]` — preserves runtime behavior, restores Pyright element narrowing, both errors resolved
- **`library/backend/api_modular/translations.py::on_demand_translate` Optional narrow**: `_validate_on_demand_request` returns `(None, None, err)` on failure and `(locale, requested_ids, None)` on success, but Pyright could not narrow `requested_ids` after the `if err: return err` guard. Added an explicit `assert requested_ids is not None` documenting the invariant — fixes `reportOptionalSubscript` at the downstream `requested_ids[:60]` slice. Runtime behavior unchanged; assertion only runs when the function reaches the slice (which it can only do when the validator returned the success tuple)
- **Production-code Pyright Optional narrowing across 14 modules**: full Phase 6 type-error sweep eliminated all 50 prod-code Pyright errors. Patterns fixed: (a) Optional ID/object narrowing after `if x is None: return` guards via `assert x is not None` in `library/auth/cli.py` (User.id), `library/backend/api_modular/auth_registration.py` (claim-token resolver result), `library/backend/api_modular/auth_webauthn.py` (verify_webauthn_credential result), `library/backend/api_modular/subtitles.py` (loader Union narrowing), `library/backend/api_modular/utilities_crud.py` (validator result). (b) `_auth_mod()` accessors in `auth_admin.py`, `auth_registration.py`, `auth_webauthn.py` now raise `RuntimeError` if the parent `api_modular.auth` module is genuinely absent — eliminates 48 chained `None.attribute` errors at email/repo/setup_totp call sites (raise is unreachable at runtime — auth_admin/registration/webauthn are only imported transitively from `api_modular.auth`). (c) Lazy-import-with-fallback patterns in `library/scanner/import_single.py`, `library/scanner/add_new_audiobooks.py`, `library/backend/api_modular/position_sync.py`, `library/scripts/google_play_processor.py`, and `library/localization/translation/deepl_translate.py` migrated to `TYPE_CHECKING`-guarded imports or explicit `Callable[..., Any] | None` return annotations — eliminates `reportPossiblyUnboundVariable` for `OpenLibraryClient`, `MP3`/`APIC`/`OggOpus`/`Picture`, `PositionRepository` family, and `GlossaryError`. (d) `library/auth/database.py` sqlcipher3 fallback migrated to `TYPE_CHECKING` guard so `sqlcipher.Connection`/`sqlcipher.connect`/`sqlcipher.DatabaseError` type expressions resolve. (e) `library/auth/totp.py:107` qrcode `img.save(buffer, format="PNG")` annotated `# type: ignore[call-arg]` — qrcode's stub omits the kwarg but runtime passes it through to PIL unchanged. (f) `library/backend/api_modular/__init__.py:193` `init_queue(database_path, project_root)` guarded with `if project_root is None: raise RuntimeError` because the parameter has a `None` default but the callee requires `Path`. (g) `library/backend/api_modular/auth_admin.py` audit-log endpoint list comprehension now filters `if e is not None` since `AuditLog.from_row` is typed `Optional[AuditLog]` (the None case is unreachable when iterating fetched rows, but the type checker can't see that)
- **Test-suite Pyright Optional narrowing across 32 test modules**: companion sweep to the production-code fix eliminated all remaining Pyright errors in the test suite. Eight commits narrowed Optional return values and added `# type: ignore` annotations with explanatory codes across `test_auth.py`, `test_auth_api.py`, `test_auth_api_coverage.py`, `test_auth_api_extended.py`, `test_auth_webauthn.py`, `test_auth_webauthn_flows.py`, `test_admin_user_management.py`, `test_enrich_single.py`, `test_multi_session.py`, `test_player_navigation_persistence.py`, `test_maintenance_scheduler_coverage.py`, `test_inbox.py`, `test_auth_ui_e2e.py`, `test_audit_log.py`, `test_auth_security.py`, `test_user_settings.py`, `test_progress_streaming.py`, `test_session_grace_period.py`, `test_credential_reset_claim_lifecycle.py`, `test_asin.py`, `test_auth_docker.py`, `test_auth_backup.py`, `test_auth_cleanup_task.py`, `test_auth_database.py`, `test_auth_integration.py`, `test_auth_method_switch_claim_lifecycle.py`, `test_auth_performance.py`, `test_add_new_audiobooks.py`, `test_batch_translate.py`, and others. Patterns identical to the production sweep (`assert x is not None`, explicit `if x is not None:` guards, `# type: ignore[union-attr]` at unavoidable call sites). Pyright now reports 0 errors and 0 warnings across the entire codebase — both production and test code
- **Pyright warning suppressions for 95 stub-gap and runtime-dynamic sites**: four targeted passes added `# type: ignore[attr-defined]` and `# type: ignore[import-untyped]` at sites where third-party stubs are absent or incomplete and the runtime behaviour is verified correct. Categories: (1) `sqlcipher3` / `qrcode` stub-gap warnings in `library/auth/database.py` (4 sites) and `library/auth/totp.py` (1 site) — Connection/connect/DatabaseError and the `constants` submodule exist at runtime but are not in the published stubs. (2) Optional-dependency import warnings for `gevent` / `torch` / `whisper` / `mutagen` — imports already guarded by `try/ImportError` or `HAS_*` checks; suppressed in `library/backend/api_server.py`, `library/backend/api_modular/websocket.py`, and the localization GPU modules. (3) Dynamic `sys.path` import warnings in modules and tests that add `library/` to `sys.path` at runtime — suppressed with `# type: ignore[import-not-found]` at the import sites where the module is reachable at runtime. (4) Dynamic-attribute warnings for Flask `Blueprint`, `Module`, and `Response` objects in `library/backend/api_modular/auth_registration.py`, `auth_admin.py`, and `auth_webauthn.py` — attributes attached at registration time are not visible to Pyright's static analysis but are always present at runtime
- **webauthn / passkey fixture `assert-before-if` regression in `test_auth_webauthn_flows.py`**: Phase 6b's Optional-narrowing pass inserted `assert existing is not None` immediately before `if existing: return existing` in the `_make_passkey_user` and `_make_fido2_user` test helpers. Because the intent of those helpers is to create the user on first call and return the existing one on subsequent calls, `existing` is legitimately `None` on the first call — making the assert a hard `AssertionError` that broke 7 tests (`TestLoginWebAuthnBegin::test_begin_passkey_success`, `test_begin_fido2_success`, `TestLoginWebAuthnComplete::test_complete_success`, `test_complete_remember_me_false`, `test_complete_fido2_user`, `test_complete_verification_fails`, `test_complete_invalid_challenge_format`). Fixed by replacing `if existing:` with `if existing is not None:` — this gives Pyright identical Optional narrowing without the semantics-breaking assertion
- **Dockerfile `common_utils` module missing from `COPY` block**: `library/common_utils/secret_resolver.py` was introduced in Phase 6a but the Dockerfile `COPY` block was not updated, causing the container to exit on startup with `ModuleNotFoundError: No module named 'common_utils'`. The API health check and all Docker-based tests failed until the `COPY library/common_utils/ /app/common_utils/` line was added
- **Dockerfile OpenSSL pin updated `3.5.5-1~deb13u2 → 3.5.6-1~deb13u1`**: Debian Trixie published `openssl 3.5.6-1~deb13u1` to `trixie-security`; `apt-get install -y openssl=3.5.5-1~deb13u2` fails with a downgrade error when the newer version is the only available candidate. Pin updated so `docker buildx build` succeeds on current Trixie mirrors
- **Playwright browser-binary fixture converts `Error` to `pytest.skip`**: `test_auth_ui_e2e.py`'s browser fixture raised an unhandled `playwright.Error: Executable doesn't exist` when Playwright's Chromium binary was absent (dev machine without `playwright install`), producing 6 fixture `ERROR` entries instead of clean `SKIP`s. Wrapped in `try/except` so missing-binary conditions produce `pytest.skip("playwright browser not installed")` — expected on dev machines; tests run fully on the test VM where browsers are installed
- **`ruff format` drift corrected in 3 files after test-pyright commits**: `library/common_utils/secret_resolver.py`, `library/tests/test_secret_resolver.py`, and `library/tests/test_audit.py` accumulated minor formatting drift during the iterative type-narrowing passes. `ruff format` normalised all three; no logic changes
- **`ruff format` applied to 9 pre-existing test files**: `library/tests/test_auth_admin.py`, `test_auth_backup.py`, `test_auth_database.py`, `test_auth_docker.py`, `test_auth_integration.py`, `test_auth_method_switch_claim_lifecycle.py`, `test_auth_performance.py`, `test_add_new_audiobooks.py`, and `test_batch_translate.py` had accumulated formatting drift prior to this release. Pure whitespace and quote normalization — no logic changes
- **`venv` synced to Dependabot-merged requirement floors and `mando` constraint corrected**: 3 production packages (requests 2.34.0→2.34.2, cbor2 6.0.1→6.1.1, idna 3.13→3.16) and 9 dev-tool packages were below `requirements.txt` / `requirements-dev.txt` floors after Dependabot PRs merged the floor bumps but the venv was not reinstalled. `mando` constraint in `requirements-dev.txt` also corrected from `>=0.8.2,<0.9` (which radon's `<0.8` transitive ceiling makes unresolvable) to `>=0.7.1,<0.8` — matching the existing inline comment and radon's cap. `pip-audit --strict` now reports "No known vulnerabilities found" (clears `GHSA-jjg7-2v4v-x38h` / idna < 3.15)
- **`upgrade.sh::create_backup` SC2012 suppressed on deliberate `ls` usage**: `shellcheck` flagged the `ls -1d ... | sort -r` filename-sort pattern at line 544 with SC2012 ("Use find instead of ls"). A `# shellcheck disable=SC2012` directive added inline — the existing comment block (lines 539–542) documents why lexical filename sort via `ls` is intentional (the `YYYYMMDD-HHMMSS` suffix makes filename order identical to mtime order without `find`'s non-deterministic directory-entry traversal)

### Security

- **CodeQL alerts [#532](https://github.com/TheBoscoClub/Audiobook-Manager/security/code-scanning/532) and [#534](https://github.com/TheBoscoClub/Audiobook-Manager/security/code-scanning/534) formally dismissed as false positives**. The v8.3.10.7 release added sanitization at both sites (`library/backend/api_modular/streaming_translate.py::_safe_log_value` applies `urllib.parse.quote(s, safe="-._~:/=,@()_ ")` as the final stage, percent-encoding any residual CR/LF/null; `library/backend/api_modular/auth_shared.py::set_session_cookie` validates the token against `_SAFE_SESSION_TOKEN_RE = r"^[A-Za-z0-9_\-+/=.]{16,512}$"` and raises `ValueError` BEFORE `response.set_cookie`). CodeQL re-scanned at commit `94730ee8` and continued to flag both because its taint-tracking does not model `urllib.parse.quote` with a custom `safe` parameter as a sanitizer, nor `re.match` as type narrowing. Manual review confirmed no exploit path exists; alerts dismissed with detailed reasoning via `gh api -X PATCH …/code-scanning/alerts/{532,534} -f state=dismissed -f dismissed_reason="false positive"`. The v8.3.10.7 CHANGELOG claimed closure but the dismissal API call was never made — fixed in this release
- **CodeQL alerts [#535](https://github.com/TheBoscoClub/Audiobook-Manager/security/code-scanning/535) and [#536](https://github.com/TheBoscoClub/Audiobook-Manager/security/code-scanning/536) dismissed as false positives** (`py/reflective-xss` on internal validator helpers that return only static literal error strings). Alert #535: `library/backend/api_modular/translations.py` — `_validate_on_demand_request` (L801–820) returns only literal strings; `_parse_on_demand_ids` (L725–731) raises `ValueError` with static text; no user input reaches the response body. Alert #536: `library/backend/api_modular/utilities_crud.py` — `_validate_bulk_request` (L148–185) uses `entity_label` as a hardcoded literal from internal callers, not user input. Both dismissed via `gh api -X PATCH .../code-scanning/alerts/{535,536}` with detailed rationale comments. Verified state=dismissed

## [8.4.0.0] - 2026-05-16

### Added

- **Pointer-pattern secret resolution for SMTP, DeepL, RunPod credentials**: Operators can now store `SMTP_PASS`, `AUDIOBOOKS_DEEPL_API_KEY`, and `AUDIOBOOKS_RUNPOD_API_KEY` in separate 0600 files referenced by `*_FILE` env vars (e.g. `SMTP_PASS_FILE=/etc/audiobooks/smtp-pass`) instead of inline in `audiobooks.conf`. Mirrors the existing pattern used by `AUTH_KEY_FILE` and `CF_TOKEN_FILE`. Reader precedence: inline env var → `*_FILE` pointer → default. Backwards-compatible — existing inline values keep working unchanged
- **Library-wide secret resolver `library/common_utils/secret_resolver.py`**: New `resolve_secret(name, default)` helper used by `auth/audit.py`, `auth/inbox_cli.py`, `backend/api_modular/auth_email.py`, `localization/config.py`, `localization/gpu_health.py`, `translation_monitor/notify.py`, and `scripts/email-report.py`. Centralizes credential resolution logic — no more scattered `os.environ.get()` patterns for secrets. Lives in `library/common_utils/` (not `library/utils/`) to avoid shadowing the existing `library/scripts/utils/` namespace consumed by `from utils.openlibrary_client import …` patterns
- **Stub credential files at install time**: `install.sh` and `upgrade.sh` create empty 0600 `audiobooks:audiobooks` stubs at `/etc/audiobooks/smtp-pass`, `/etc/audiobooks/deepl-api-key`, and `/etc/audiobooks/runpod-api-key` (guarded by `[[ ! -f ]]`, never overwrites existing). Operators can `echo "secret" | sudo tee /etc/audiobooks/<name>` to populate
- **20 unit tests for the resolver** in `library/tests/test_secret_resolver.py` — 100% coverage of `secret_resolver.py`. Plus an integration test in `library/tests/test_audit.py::TestSendNotificationEmail::test_send_reads_password_from_smtp_pass_file` exercising the end-to-end SMTP path with `SMTP_PASS_FILE` instead of `SMTP_PASS`

### Changed

- **`etc/audiobooks.conf.example`**: documents the new `*_FILE` keys with commented examples + precedence note. Adds a "Credential file alternatives" subsection covering the inline-vs-file alternatives for SMTP / DeepL / RunPod credentials
- **`docs/EMAIL-SETUP.md`**: new "Storing the API key in a separate file (`SMTP_PASS_FILE`)" subsection covering the 0600 stub workflow plus a symlink-to-user-credential-store example
- **`docs/ARCHITECTURE.md`**: new "Credential Resolution (v8.4.0.0+)" subsection under "Configuration Priority" documenting the resolver precedence, file-location convention, and cross-reference to the existing `AUTH_KEY_FILE` / `CF_TOKEN_FILE` patterns
- **`scripts/install-manifest.sh`**: declares the three new credential file paths in a new `OPTIONAL_CREDENTIAL_FILES` array so `reconcile-filesystem.sh` and audit tooling are aware of them. Format: `<path>|<owner>:<group>|<mode>|<env-var-name>`

### Fixed

- **Phase 10a VM audit — `scripts/batch-translate.py::_configure_env` bash-quoted value injection**: `_configure_env` read `/etc/audiobooks/audiobooks.conf` (format: `KEY="value"`) and called `os.environ.setdefault(key.strip(), val.strip())`. The `val.strip()` preserved the surrounding double-quotes, injecting `'"5001"'` as `AUDIOBOOKS_API_PORT`; downstream `config.py::int(get_config("AUDIOBOOKS_API_PORT"))` raised `ValueError: invalid literal for int() with base 10: '"5001"'`. Fixed by stripping quotes after whitespace: `cleaned = val.strip().strip('"').strip("'")`. Detected via `pytest` on the test VM under `<test-vm-name>` (pristine BTRFS restore + fresh `install.sh --system`) — contamination caused 77 failures across the full suite; production was unaffected since batch-translate is a standalone script run interactively, not via systemd
- **Phase 10a VM audit — repo-structure tests fail in deployed environments**: 15 test modules (e.g. `test_upgrade_behavioral.py`, `test_cachebust_automation.py`, `test_caddy_port_substitution.py`) open `upgrade.sh`, `install.sh`, `caddy/audiobooks.conf`, and `systemd/` from a project checkout. When `pytest` runs from `/opt/audiobooks/library/` after `install.sh`, none of those files exist and every test raises `FileNotFoundError`. Added `pytestmark = pytest.mark.requires_repo_source` to all 15 modules and an auto-skip gate in `conftest.py::pytest_collection_modifyitems` that skips the entire marker cohort when `PROJECT_ROOT / "upgrade.sh"` is absent — clean `SKIP` instead of `ERROR`
- **Phase 10a VM audit — `test_provider_agnostic.py` `FileNotFoundError` in deployed environment**: `test_install_sh_template_documents_runpod_stt_stubs` opened `REPO_ROOT / "install.sh"` which resolves to `/opt/audiobooks/install.sh` (not present). Fixed with `@pytest.mark.skipif(not (REPO_ROOT / "install.sh").exists(), reason="...")`. Also fixed `ModuleNotFoundError: No module named 'library'` for the 3 tests that used `from library.backend.api_modular import …` by adding `PROJECT_ROOT` to `sys.path` at the top of `conftest.py`
- **Phase 10a VM audit — `conftest.py` `sys.path` missing `PROJECT_ROOT`**: `pytest` run from `library/` had `LIBRARY_DIR` on `sys.path` but not the parent `PROJECT_ROOT`; imports of the form `from library.backend.api_modular …` failed with `ModuleNotFoundError`. Added `sys.path.insert(0, str(PROJECT_ROOT))` at conftest init

- **`library/backend/api_modular/auth_email.py::_get_email_config` return type precision**: bare `-> tuple` annotation caused Pyright to lose element types, which in turn made `admin_email = os.environ.get("ADMIN_EMAIL", smtp_from)` infer as `str | None` and triggered two `reportArgumentType` errors at the downstream `msg["To"] = admin_email` and `server.sendmail(..., admin_email, ...)` call sites (lines 178, 186). Tightened to `-> tuple[str, int, str, str, str]` — preserves runtime behavior, restores Pyright element narrowing, both errors resolved
- **`library/backend/api_modular/translations.py::on_demand_translate` Optional narrow**: `_validate_on_demand_request` returns `(None, None, err)` on failure and `(locale, requested_ids, None)` on success, but Pyright could not narrow `requested_ids` after the `if err: return err` guard. Added an explicit `assert requested_ids is not None` documenting the invariant — fixes `reportOptionalSubscript` at the downstream `requested_ids[:60]` slice. Runtime behavior unchanged; assertion only runs when the function reaches the slice (which it can only do when the validator returned the success tuple)
- **Production-code Pyright Optional narrowing across 14 modules**: full Phase 6 type-error sweep eliminated all 50 prod-code Pyright errors. Patterns fixed: (a) Optional ID/object narrowing after `if x is None: return` guards via `assert x is not None` in `library/auth/cli.py` (User.id), `library/backend/api_modular/auth_registration.py` (claim-token resolver result), `library/backend/api_modular/auth_webauthn.py` (verify_webauthn_credential result), `library/backend/api_modular/subtitles.py` (loader Union narrowing), `library/backend/api_modular/utilities_crud.py` (validator result). (b) `_auth_mod()` accessors in `auth_admin.py`, `auth_registration.py`, `auth_webauthn.py` now raise `RuntimeError` if the parent `api_modular.auth` module is genuinely absent — eliminates 48 chained `None.attribute` errors at email/repo/setup_totp call sites (raise is unreachable at runtime — auth_admin/registration/webauthn are only imported transitively from `api_modular.auth`). (c) Lazy-import-with-fallback patterns in `library/scanner/import_single.py`, `library/scanner/add_new_audiobooks.py`, `library/backend/api_modular/position_sync.py`, `library/scripts/google_play_processor.py`, and `library/localization/translation/deepl_translate.py` migrated to `TYPE_CHECKING`-guarded imports or explicit `Callable[..., Any] | None` return annotations — eliminates `reportPossiblyUnboundVariable` for `OpenLibraryClient`, `MP3`/`APIC`/`OggOpus`/`Picture`, `PositionRepository` family, and `GlossaryError`. (d) `library/auth/database.py` sqlcipher3 fallback migrated to `TYPE_CHECKING` guard so `sqlcipher.Connection`/`sqlcipher.connect`/`sqlcipher.DatabaseError` type expressions resolve. (e) `library/auth/totp.py:107` qrcode `img.save(buffer, format="PNG")` annotated `# type: ignore[call-arg]` — qrcode's stub omits the kwarg but runtime passes it through to PIL unchanged. (f) `library/backend/api_modular/__init__.py:193` `init_queue(database_path, project_root)` guarded with `if project_root is None: raise RuntimeError` because the parameter has a `None` default but the callee requires `Path`. (g) `library/backend/api_modular/auth_admin.py` audit-log endpoint list comprehension now filters `if e is not None` since `AuditLog.from_row` is typed `Optional[AuditLog]` (the None case is unreachable when iterating fetched rows, but the type checker can't see that)
- **Test-suite Pyright Optional narrowing across 32 test modules**: companion sweep to the production-code fix eliminated all remaining Pyright errors in the test suite. Eight commits narrowed Optional return values and added `# type: ignore` annotations with explanatory codes across `test_auth.py`, `test_auth_api.py`, `test_auth_api_coverage.py`, `test_auth_api_extended.py`, `test_auth_webauthn.py`, `test_auth_webauthn_flows.py`, `test_admin_user_management.py`, `test_enrich_single.py`, `test_multi_session.py`, `test_player_navigation_persistence.py`, `test_maintenance_scheduler_coverage.py`, `test_inbox.py`, `test_auth_ui_e2e.py`, `test_audit_log.py`, `test_auth_security.py`, `test_user_settings.py`, `test_progress_streaming.py`, `test_session_grace_period.py`, `test_credential_reset_claim_lifecycle.py`, `test_asin.py`, `test_auth_docker.py`, `test_auth_backup.py`, `test_auth_cleanup_task.py`, `test_auth_database.py`, `test_auth_integration.py`, `test_auth_method_switch_claim_lifecycle.py`, `test_auth_performance.py`, `test_add_new_audiobooks.py`, `test_batch_translate.py`, and others. Patterns identical to the production sweep (`assert x is not None`, explicit `if x is not None:` guards, `# type: ignore[union-attr]` at unavoidable call sites). Pyright now reports 0 errors and 0 warnings across the entire codebase — both production and test code
- **Pyright warning suppressions for 95 stub-gap and runtime-dynamic sites**: four targeted passes added `# type: ignore[attr-defined]` and `# type: ignore[import-untyped]` at sites where third-party stubs are absent or incomplete and the runtime behaviour is verified correct. Categories: (1) `sqlcipher3` / `qrcode` stub-gap warnings in `library/auth/database.py` (4 sites) and `library/auth/totp.py` (1 site) — Connection/connect/DatabaseError and the `constants` submodule exist at runtime but are not in the published stubs. (2) Optional-dependency import warnings for `gevent` / `torch` / `whisper` / `mutagen` — imports already guarded by `try/ImportError` or `HAS_*` checks; suppressed in `library/backend/api_server.py`, `library/backend/api_modular/websocket.py`, and the localization GPU modules. (3) Dynamic `sys.path` import warnings in modules and tests that add `library/` to `sys.path` at runtime — suppressed with `# type: ignore[import-not-found]` at the import sites where the module is reachable at runtime. (4) Dynamic-attribute warnings for Flask `Blueprint`, `Module`, and `Response` objects in `library/backend/api_modular/auth_registration.py`, `auth_admin.py`, and `auth_webauthn.py` — attributes attached at registration time are not visible to Pyright's static analysis but are always present at runtime
- **webauthn / passkey fixture `assert-before-if` regression in `test_auth_webauthn_flows.py`**: Phase 6b's Optional-narrowing pass inserted `assert existing is not None` immediately before `if existing: return existing` in the `_make_passkey_user` and `_make_fido2_user` test helpers. Because the intent of those helpers is to create the user on first call and return the existing one on subsequent calls, `existing` is legitimately `None` on the first call — making the assert a hard `AssertionError` that broke 7 tests (`TestLoginWebAuthnBegin::test_begin_passkey_success`, `test_begin_fido2_success`, `TestLoginWebAuthnComplete::test_complete_success`, `test_complete_remember_me_false`, `test_complete_fido2_user`, `test_complete_verification_fails`, `test_complete_invalid_challenge_format`). Fixed by replacing `if existing:` with `if existing is not None:` — this gives Pyright identical Optional narrowing without the semantics-breaking assertion
- **Dockerfile `common_utils` module missing from `COPY` block**: `library/common_utils/secret_resolver.py` was introduced in Phase 6a but the Dockerfile `COPY` block was not updated, causing the container to exit on startup with `ModuleNotFoundError: No module named 'common_utils'`. The API health check and all Docker-based tests failed until the `COPY library/common_utils/ /app/common_utils/` line was added
- **Dockerfile OpenSSL pin updated `3.5.5-1~deb13u2 → 3.5.6-1~deb13u1`**: Debian Trixie published `openssl 3.5.6-1~deb13u1` to `trixie-security`; `apt-get install -y openssl=3.5.5-1~deb13u2` fails with a downgrade error when the newer version is the only available candidate. Pin updated so `docker buildx build` succeeds on current Trixie mirrors
- **Playwright browser-binary fixture converts `Error` to `pytest.skip`**: `test_auth_ui_e2e.py`'s browser fixture raised an unhandled `playwright.Error: Executable doesn't exist` when Playwright's Chromium binary was absent (dev machine without `playwright install`), producing 6 fixture `ERROR` entries instead of clean `SKIP`s. Wrapped in `try/except` so missing-binary conditions produce `pytest.skip("playwright browser not installed")` — expected on dev machines; tests run fully on the test VM where browsers are installed
- **`ruff format` drift corrected in 3 files after test-pyright commits**: `library/common_utils/secret_resolver.py`, `library/tests/test_secret_resolver.py`, and `library/tests/test_audit.py` accumulated minor formatting drift during the iterative type-narrowing passes. `ruff format` normalised all three; no logic changes

### Security

- **CodeQL alerts [#532](https://github.com/TheBoscoClub/Audiobook-Manager/security/code-scanning/532) and [#534](https://github.com/TheBoscoClub/Audiobook-Manager/security/code-scanning/534) formally dismissed as false positives**. The v8.3.10.7 release added sanitization at both sites (`library/backend/api_modular/streaming_translate.py::_safe_log_value` applies `urllib.parse.quote(s, safe="-._~:/=,@()_ ")` as the final stage, percent-encoding any residual CR/LF/null; `library/backend/api_modular/auth_shared.py::set_session_cookie` validates the token against `_SAFE_SESSION_TOKEN_RE = r"^[A-Za-z0-9_\-+/=.]{16,512}$"` and raises `ValueError` BEFORE `response.set_cookie`). CodeQL re-scanned at commit `94730ee8` and continued to flag both because its taint-tracking does not model `urllib.parse.quote` with a custom `safe` parameter as a sanitizer, nor `re.match` as type narrowing. Manual review confirmed no exploit path exists; alerts dismissed with detailed reasoning via `gh api -X PATCH …/code-scanning/alerts/{532,534} -f state=dismissed -f dismissed_reason="false positive"`. The v8.3.10.7 CHANGELOG claimed closure but the dismissal API call was never made — fixed in this release

## [8.3.10.7] - 2026-05-12

### Added

- **`library/scanner/utils/text_normalize.py`** — `normalize_freetext(value)` helper wrapping `html.unescape()` with `None`/non-string passthrough. Single canonical entry point for decoding HTML entities (`&quot;`, `&nbsp;`, `&amp;`, numeric and hex forms) that arrive in free-text fields from external sources (Opus comment tags, Audible API). Idempotent; 12 unit tests in `library/tests/test_text_normalize.py` pin the contract, including a regression case reproducing the literal description prefix that broke prod row 116208 on 2026-05-12

### Changed

- **Library card play / sample / edition buttons use event delegation instead of inline `onclick="...JSON.stringify(book)..."`**: `library/web-v2/js/library.js::createBookCard` and `renderEditionItem` now emit `data-book-id` / `data-edition-id` attributes on `.btn-play`, `.btn-sample`, and `.btn-play-edition`. A single delegated click handler installed on `#books-grid` in `setupEventListeners` looks the book or edition up in the new `this.booksById` / `this.editionsById` in-memory `Map`s (populated by `createBookCard` and `renderEditions`) and invokes `shellPlay(book, true)`. The previous pattern stuffed the entire book object into an HTML attribute via `JSON.stringify(book).replace(/"/g, "&quot;")`, which collided with any free-text field that already contained the literal string `&quot;` — the browser HTML-decoded both the delimiter placeholders and the in-content entities, producing a JS `SyntaxError` that silently killed the play action with no network request fired. The new architecture never serializes the book object into an HTML attribute, eliminating that entire failure class
- **Audible enricher decodes HTML entities at ingestion**: `library/scripts/enrichment/provider_audible.py` (modular path), `library/scripts/enrich_single.py`, and `library/scripts/enrich_from_audible.py` (legacy fallbacks) now pass `publisher_summary`, `merchandising_summary`, `subtitle`, and `editorial_reviews[].review_text` through `normalize_freetext` before storage. Defensive — Audible delivers `&quot;` and `&nbsp;` inside these fields and downstream renderers treat the columns as plain text
- **Scanner decodes HTML entities in Opus `comment` / `description` tags**: `library/scanner/metadata_utils.py::get_file_metadata` wraps the description extraction in `normalize_freetext`. This is the exact ingestion path that introduced the entity-encoded text into prod row 116208 (audiobook had no Audible enrichment yet — `audible_enriched_at IS NULL` — so the description came directly from the converted Opus file's comment tag)

### Fixed

- **The Dawn of Everything (audiobook 116208) doesn't play — prod hot-patch + code hardening**: a literal `&quot;` prefix in the `description` column for one row collided with the library card's inline `onclick` JSON-stringify pattern, throwing a JS `SyntaxError` before `shellPlay()` could fire — the browser made zero `/api/stream/116208` requests for 2 days. **Prod hot-patch (2026-05-12)**: HTML-decoded `&quot;` → `"` (and `&nbsp;` → U+00A0) in row 116208's `description` via direct SQL update; original column value preserved at `/var/lib/audiobooks/db/dawn-116208-desc.pre-hotpatch.txt`. **Code fix**: the importer hardening (above) prevents recurrence; the card-render refactor (above) prevents the entire bug class for future entity-bearing fields
- **`urllib3` bumped `>=2.3.0 → >=2.7.0`** in `library/requirements.txt` to clear `CVE-2026-44431` and `CVE-2026-44432` (installed was 2.6.3); `requirements-docker.txt` synced — `gunicorn` floor raised from `>=23.0.0` to `>=26.0.0` to match the native requirements floor and actual installed version
- **`library/backend/api_modular/search_cjk.py` conditional `Style` import annotated**: optional `pypinyin` import shadowed the `Style` name in the fallback branch; annotated with `# type: ignore[no-redef]` so mypy retains correct narrowing in both branches
- **`library/scripts/generate_hashes.py` parallel-fork branch unbound variable fixed**: replaced `conn = None` (which mypy couldn't narrow across the fork) with a `conn_closed` bool flag so mypy retains narrowing without losing the connection handle
- **`library/tests/test_generate_hashes.py` bandit B108 resolved**: hardcoded `/tmp` path replaced with `tempfile.gettempdir()` so the test is portable and passes bandit's insecure-tempfile check
- **Ruff format + isort applied to 7 files** (5 auth modules, 2 test files) and Prettier applied to `library/web-v2/js/library.js`; `shell.js:1018` uses optional catch binding instead of unused `_e` variable — commit `3d987c6d`
- **`install.sh` no longer generates an unexpanded `${AUDIOBOOKS_DATA}` directory under `/opt/audiobooks/`**: the system-install and user-install heredocs wrote `AUDIOBOOKS_LIBRARY="${AUDIOBOOKS_DATA}/Library"` (and the matching `SOURCES`/`SUPPLEMENTS` keys) into `/etc/audiobooks/audiobooks.conf`. `systemd`'s `EnvironmentFile=` parser does NOT expand `${VAR}` references, so any shell script started by `audiobook-mover` / `audiobook-converter` inherited the literal string and then `mkdir -p "$AUDIOBOOKS_LIBRARY"` produced `/opt/audiobooks/${AUDIOBOOKS_DATA}/Library`. Fix: omit those three keys from the generated conf so the values fall through to `lib/audiobook-config.sh`'s shell-expanded defaults (the Python side already computes the same paths in `library/config.py`). Operators who want a non-default layout still override via `AUDIOBOOKS_DATA` itself or by uncommenting the per-key lines in `etc/audiobooks.conf.example`
- **`install.sh` `AUTH_ENABLED` default flipped `"false" → "true"`** in both heredocs so fresh installs (including the `/test` test VM) match prod/QA's authenticated posture out of the box. Single-user Docker remains `false` per `feedback_docker_single_user.md` — that path is in `docker-compose.yml`, not in `install.sh`
- **`scripts/smoke_probe.sh` no longer false-negatives on the DB schema check**: pending writes in `audiobooks.db-wal` could leave the main file out of sync when the probe ran. Added `PRAGMA wal_checkpoint(TRUNCATE)` before each schema query, plus switched the column/table membership check from `grep -x` to `grep -Fxq` with an awk whitespace-trim so column or table names containing regex metacharacters match exactly. Result: `install.sh` exits 0 on a clean install (previously, the smoke-probe failure masked the real exit-code semantics)

### Security

- **CodeQL alert remediation — closed [GHAS #533](https://github.com/TheBoscoClub/Audiobook-Manager/security/code-scanning/533), [#534](https://github.com/TheBoscoClub/Audiobook-Manager/security/code-scanning/534), [#532](https://github.com/TheBoscoClub/Audiobook-Manager/security/code-scanning/532)**: three open alerts surfaced 2026-05-10 against `library/backend/api_modular/streaming_translate.py` and `library/backend/api_modular/auth_shared.py` are now closed by sanitization at the boundary
  - **`py/reflective-xss` (#533, high) — `streaming_translate.py::_parse_stream_request`**: the validator previously returned a `(jsonify(...), 400)` tuple built inside the function that received the user-controlled JSON payload; CodeQL traced taint from `request.get_json()` through that tuple to the route handler's `return err`. Refactored to return a fixed sentinel string (`"missing"` / `"invalid"`); the route handler now looks up a constants-only `_STREAM_REQUEST_ERRORS` table and emits `jsonify(body), status` from constants, severing the taint path from `request` to the response
  - **`py/log-injection` (#534, medium) — `streaming_translate.py::_safe_log_value`**: existing regex-based CRLF scrub (`_LOG_SCRUB_RE.sub("_", ...)`) was a custom sanitizer CodeQL does not model. Final stage now applies `urllib.parse.quote(..., safe="-._~:/=,@()_ ")` — a stdlib-recognized sanitizer — so any control byte that slipped past the regex is percent-encoded (`%0A`, `%0D`, `%XX`) before logging. Behavior preserved for all 94 existing `_safe_log_value` unit tests
  - **`py/cookie-injection` (#532, medium) — `auth_shared.py::set_session_cookie`**: helper accepted any `str` and forwarded it to `Response.set_cookie`. Added module-level `_SAFE_SESSION_TOKEN_RE = ^[A-Za-z0-9_\-+/=.]{16,512}$` allowlist matching the format of `secrets.token_urlsafe` / `token_hex` / base64 random tokens; `set_session_cookie` now raises `ValueError("invalid session token format")` if the token fails the allowlist, defeating header-splitting / cookie-fixation if a tainted value ever reaches the helper

## [8.3.10.6] - 2026-05-09

### Added

- **`pyrightconfig.json`** added to project root — sets `extraPaths` to match the runtime `sys.path` manipulation in `library/web-v2/proxy_server.py` and `library/web-v2/redirect_server.py` so pyright can resolve their sibling imports without reporting false-positive "module not found" errors
- **Test coverage backfilled for `library/scripts/generate_hashes.py`** (18% → 88%) and `library/scanner/utils/sampler_hook.py` (56% → 100%) — both modules had minimal coverage because their command-line entry-points were never invoked from the test suite; new fixtures drive them end-to-end. 21 `ResourceWarning` unclosed `sqlite3` connections eliminated across both modules and their test fixtures by wrapping connections in `with` context managers
- **`docs/STORAGE-CAPACITY.md`** — new reference document capturing the `AUDIOBOOKS_DATABASE` target (`/var/lib/audiobooks`) NVMe capacity constraints (400 GB usable), a table of major storage consumers (`streaming-audio/` segment cache, `db/`, `auth.db`, covers, logs), and an operator retention proposal for `streaming-audio/` segments (safe to prune once `chapter_translations_audio` row exists for a `(audiobook_id, chapter_index, locale)` triple)
- **`ACKNOWLEDGEMENTS.md` license entries** for three runtime dependencies under the project's source-distribution model: `mutagen` (GPL-2.0+, audio metadata), `edge-tts` (LGPL-3.0+, Chinese TTS), `text-unidecode` (GPL/Artistic, CJK transliteration)

### Changed

- **Auth subsystem cyclic-import resolved — `auth_shared.py` extracted as leaf module**: `library/backend/api_modular/auth_shared.py` (756 lines) owns the shared contract every auth-family blueprint needs — the `auth_bp` Flask Blueprint, `_auth_db` handle, session-cookie helpers, all `@*_required` / `@*_if_enabled` decorators, `get_current_user`, `require_current_user`, and pure validation helpers. Nothing in `auth_shared.py` imports from any other `auth_*` module in `api_modular`, breaking the cycle that previously caused intermittent `ImportError` under certain test isolation orderings. `auth.py` re-exports every public name so existing `from .auth import X` callers and tests that patch `backend.api_modular.auth.X` continue to work unchanged. Commit `a182f5f4` (Wave A)
- **`auth.py` uses PEP 562 `__getattr__` for rebindable module-level state** — test isolation requires patching `auth._auth_db` and `auth._db_path` between test cases; a naïve re-export loses the binding when the test patches the name after import. The `__getattr__` hook defers the attribute lookup to `auth_shared` at call time rather than at import time, so patches to `auth_shared._auth_db` are visible through `auth._auth_db` in the same test. Commit `97c98c3a` (Wave B)
- **27 `innerHTML` assignments in `library/web-v2/js/library.js` and `library/web-v2/js/utilities.js` annotated with `// nosec:` comments** documenting their escape mechanism (e.g., `DOMPurify.sanitize()`, server-controlled strings, numeric values, `textContent` equivalents) — commit `3492cf6b` reduces false-positive CodeQL `js/xss` signals on reviewed and safe assignments
- **11 bare `# type: ignore` and `# noqa` suppressions carry rule codes + explanatory reasons** (`search_cjk`, `backfill_pinyin_sort`, `test_provider_agnostic`, `sampler-reconcile`) so future maintainers can distinguish genuine limitations from overlooked fixable issues — commit `f0190dfd`
- **45 ruff `I001` isort violations resolved**, `.dockerignore` augmented with `.snapshots/`, `.btrbk-snapshots/`, `library/.test-sandbox/` to exclude BTRFS and test-sandbox artifacts from Docker build context, `.semgrepignore` updated with `library/certs/*.key` — commit `2557bce2`
- **Dependency floor pins tightened**: `cbor2>=5.9.0 → >=6.0.0` (major; CBOR API stable), `gunicorn>=23.0.0 → >=26.0.0` (security/perf; was already running 26 in venv after the v8.3.10.5 in-venv bump), `eslint^10.2.1 → ^10.3.1` — commit `2557bce2`
- **`redirect_server.py` `httpd` variable latent unbound bug fixed** — `httpd` was declared in a `try:` block but referenced in the `except` and `finally:` branches without a `None` guard; pyright surfaced `reportPossiblyUnbound`; the variable is now initialised to `None` before the `try:` and the `finally:` guards with `if httpd:` — commit `2557bce2`
- **Stale "Vast.ai" comment in `scripts/audiobook-translations`** (`_probe_stt_providers` function header) replaced with provider-agnostic phrasing matching the v8.3.10.6 code reality — commit `a3056d19`
- **Type-narrowing cleanup — pre-existing pyright `reportOptionalSubscript` and dual-return-shape diagnostics resolved**: `library/backend/api_modular/translated_audio.py::_load_translated_audio_context` rewritten from a `tuple[Path, Path] | tuple[Response, int]` union return to a single `tuple[Path, Path]` happy-path return that raises a new `_TranslatedAudioContextError` for the four short-circuit cases (book-not-found, no subtitles, audio-already-exists). Pyright was previously unable to narrow the union at the call site, leading to "Object of type Response is not subscriptable" warnings on every downstream `.exists()` / Path operation. `library/backend/api_modular/streaming_translate.py::stream_chapter` now `assert`s the three `_parse_stream_request` outputs (`audiobook_id`, `chapter_index`, `locale`) are non-`None` after the error guard, restoring narrowing without `# type: ignore`. Tests updated: `library/tests/test_translated_audio.py::TestLoadTranslatedAudioContext` rewritten to use `pytest.raises(ta._TranslatedAudioContextError)` + `excinfo.value.status_code` for the 404 / no-subtitles / audio-already-exists assertions; the `_get_status()` Optional-subscript pattern (returns `dict | None`) gains explicit `assert status is not None` narrowing in 14 call sites across `TestJobStatusRegistry`, `TestAdminGenerateClosure`, and `TestUserRequestClosure`. `library/tests/test_data_migration_013_sampler_consolidation.py` consolidates three duplicate inline `_R` subprocess-result classes (which pyright flagged as conflicting redeclarations within the same function scope) into a single `_FakeProc` helper that takes an optional `stdout` constructor arg. All 4922 pytest cases still pass; ruff clean

### Removed

- **Vast.ai retired — RunPod is the sole STT/translation/TTS inference backend**: every Vast.ai code path, env var, and provider module has been expunged from the live codebase. Removed: `library/localization/stt/vastai_serverless.py` and `library/localization/tts/vastai_xtts.py` provider modules; `VASTAI_*` env vars (`AUDIOBOOKS_VASTAI_SERVERLESS_API_KEY`, `AUDIOBOOKS_VASTAI_SERVERLESS_STREAMING_ENDPOINT`, `AUDIOBOOKS_VASTAI_SERVERLESS_BACKLOG_ENDPOINT`, `AUDIOBOOKS_VASTAI_XTTS_HOST`, `AUDIOBOOKS_VASTAI_XTTS_PORT`) from `library/localization/config.py`; the `vastai` entry in `library/localization/gpu_health.py::_PROVIDERS` (the canonical helper that backs both `_probe_stt_warmth` in `streaming_translate.py` and `probe_gpu_instance_health` in `translation_monitor`); the dual-provider routing branches in `library/localization/pipeline.py::_remote_stt_candidates` and `_stt_by_explicit_name`; the Vast.ai serverless probe in `scripts/smoke_probe.sh::_probe_stt_providers`; the `AUDIOBOOKS_VASTAI_*` documentation stanzas in `install.sh` and `etc/audiobooks.conf.example`. Tests updated: `library/tests/test_provider_agnostic.py` collapsed from 4 provider scenarios to 2 (configured / not-configured) RunPod-only, `library/tests/test_gpu_health.py` simplified to RunPod-only aggregation, the entire `TestVastaiServerlessSTT` class removed from `test_localization_pipeline_coverage.py`, `test_stt_runtime_fallback.py` and `test_tts_factory.py` rewritten to exercise `WhisperSTT` / `XTTSProvider` instead of the deleted Vast.ai providers. Docs updated: `README.md`, `docs/ARCHITECTURE.md`, `docs/MULTI-LANGUAGE-SETUP.md`, `docs/STREAMING-TRANSLATION.md`, `docs/STREAMING-TRANSLATION.zh-Hans.md`, `docs/SAMPLER.md`, `docs/SERVERLESS-OPS.md`, `docs/TROUBLESHOOTING.md`, `docs/reference-system.yml`, `ACKNOWLEDGEMENTS.md`, `library/web-v2/about.html`, `library/locales/en.json`, `library/locales/zh-Hans.json`. Historical CHANGELOG entries that describe what was actually shipped at v8.3.x are intentionally preserved as release-history record. The maintainer scrapped Vast.ai for production some time ago; this release brings the codebase in line with that operational reality

### Fixed

- **CodeQL #531 — `proxy_server.py` CORS `Origin` header sanitized against CR/LF/control-character injection**: `_resolve_cors_origin()` in `library/web-v2/proxy_server.py` previously echoed the raw `Origin` request header into the `Access-Control-Allow-Origin` response header without validation. An attacker who could influence the `Origin` value (e.g., via a CRLF-injection vector) could inject arbitrary response headers. Fix: `_resolve_cors_origin()` now validates the `Origin` against a strict allowlist pattern (`^[a-zA-Z][a-zA-Z0-9+\-.]+(://)[^\r\n\x00-\x1f\x7f]*$`) and falls back to `*` on any value containing CR, LF, or other ASCII control characters — neutralising the injection surface entirely. 11 new tests in `library/tests/test_proxy_headers.py` cover the accepted/rejected boundary cases

- **iOS audio playback fix — sampler completion now consolidates `chapter.webm` so iOS WKWebView can play translated audio natively**: A listener's iPhone Chrome (Chrome iOS = WKWebView, same engine as Safari) hit a perpetual loading spinner on books like `A Dirty Job` that had only the 6-minute sampler translated. Root cause: iOS WebKit cannot play WebM containers via `MediaSource` (rejected by `MediaSource.isTypeSupported('video/webm; codecs="opus"')` even though the WebKit decoder supports the underlying Opus codec), so the per-segment MSE pipeline that drives non-iOS clients dead-ends on iOS. Books that already had `chapter_translations_audio` rows played fine via native `<audio src=…>` (e.g., `All The Light We Cannot See` — fully sampler-built); books without those rows had no fallback path. Fix: after `sampler_jobs.status` flips from `running` → `complete` in `library/backend/api_modular/streaming_translate.py::segment_complete`, the handler now calls `_consolidate_chapter_audio()` for every chapter that carries `origin='sampler' state='completed'` segments. The sampler scope can span chapters 0+1 for short opening chapters, so we consolidate every distinct `chapter_index` the sampler covered, not just chapter 0. Transition detection uses the running→complete UPDATE's `rowcount` so duplicate segment-complete callbacks (worker restart, retry) don't re-invoke ffmpeg on every call. The resulting `chapter_translations_audio` row carries `tts_provider='streaming'` and `duration_seconds` reflecting the sampler scope (~6 min, NOT the full chapter duration); the existing `INSERT OR REPLACE` semantic means later full-chapter consolidation (when the rest of the chapter streams in) transparently upgrades the row. Filtering of partial sampler rows in `library/backend/api_modular/translated_audio.py::get_book_translated_audio` stays in place — sampler rows are exposed to the player only after `sampler_jobs.status='complete'`. New data-migration `data-migrations/013_backfill_sampler_consolidation.sh` (`MIN_VERSION=8.3.10.6`) backfills `chapter_translations_audio` rows for books whose sampler completed BEFORE this fix shipped — the migration scans `sampler_jobs WHERE status='complete'`, iterates the distinct `streaming_segments.chapter_index` values for each `(audiobook_id, locale)`, and reuses the same `_consolidate_chapter_audio()` helper so the file layout, security checks, and ffmpeg invocation stay byte-identical to the live runtime (single source of truth, no duplication). New tests: `library/tests/test_streaming_tts_consolidation.py::TestSamplerCompletionTriggersConsolidation` (2 cases — happy-path + idempotency); `library/tests/test_data_migration_013_sampler_consolidation.py` (4 cases — single-chapter, multi-chapter, skip-existing, idempotent re-run)

- **Player handles "audio ended early" for partial sampler-only chapters — re-fetches with cachebust instead of advancing**: paired with the sampler-completion consolidation fix, the player needs to recognize when the audio it just finished is the partial sampler webm (~6 min) versus the true full chapter (~10–30 min). Without this, `audio.addEventListener("ended", …)` in `library/web-v2/js/shell.js` would fire at the partial duration and skip past the rest of the chapter into chapter `N+1`. Fix: new `_maybeRetryPartialChapter()` helper compares `audio.duration` against `(this.chapters[chapterIdx].end_ms - start_ms) / 1000` from `/api/audiobooks/<id>/chapters` (already loaded by `playBook`); if the played duration is below 95% of the expected chapter duration (5% tolerance for trailing-silence trim and rounding), the helper re-loads the same `/api/audiobooks/<id>/translated-audio/<chapter>/<locale>?_=<cachebust>` URL with a per-call cachebust query so HTTP caches refresh, then resumes from the position we just played to (via a `loadedmetadata` listener that restores `audio.currentTime`). Bounded retry: first retry is immediate; second retry waits 30 seconds (giving the streaming pipeline time to grow the consolidated file with newly-completed segments); after two retries with no growth, surface a one-time `shell.translationCatchingUp` toast and let the normal chapter-advance path proceed. The retry state is keyed on `${book_id}:${chapter_idx}` and cleared whenever the played duration meets the threshold. New i18n keys `shell.translationCatchingUp` added to `library/locales/en.json` and `library/locales/zh-Hans.json` (Chinese: `翻译还在生成中 — 请稍后刷新页面以继续收听。`). The new branch runs BEFORE the existing translatedEntries chapter-advance branch in the `ended` handler, so it covers partial chapters at any index (not just chapter 0)

## [8.3.10.5] - 2026-05-08

### Added

### Changed

- **`gunicorn` venv-installed 25.3.0 upgraded to 26.0.0 to match the latest stable release**. No requirements file change — floor pin in `library/requirements.txt` (`gunicorn>=23.0.0`) was already correct, drift was venv-only and resolved with `pip install --upgrade gunicorn`. Full `pytest library/tests/ --vm` sweep (5057 passed) confirmed no regressions introduced by the major bump (Audiobook-Manager /test Phase 6)
- **`mypy` dev-floor bumped 1.20.2 → 2.0.0**: `library/requirements-dev.txt` raised to `mypy>=2.0.0` after verifying mypy 2.0 produced exactly one new error (`library/backend/api_modular/collections.py:522` — `COLLECTIONS = {}` lacked an annotation), which was fixed in the same change to `dict[str, dict[str, list[int]]]`. After the fix mypy 2.0's error count matches mypy 1.20.2's pre-existing single error in `test_gpu_health.py:189`. Major bump is a no-regression migration on this codebase (Audiobook-Manager /test Phase 6)
- **`docker/whisper-server/Dockerfile` CUDA base bumped 12.2.2-cudnn8-runtime-ubuntu22.04 → 12.9.1-cudnn-runtime-ubuntu22.04**: 12.2.2 was 2 years stale and the explicit `cudnn8` suffix is no longer the upstream convention (single `cudnn` tag rolls cuDNN forward with the CUDA point release). Stays inside the CUDA 12.x line — `ctranslate2==4.4.0` and `faster-whisper==1.0.3` both support CUDA 12.x, no application-side change needed. Skipped CUDA 13.x bump because that would require independent verification of ctranslate2's CUDA 13 wheel availability and is out of scope for a routine base-image refresh. Base image pull verified against Docker Hub (digest `sha256:59e37e...`) (Audiobook-Manager /test Phase 6)
- **Other minor/patch venv bumps (drift below latest)**: `certifi` 2026.2.25→2026.4.22, `click` 8.3.2→8.3.3, `filelock` 3.28.0→3.29.0, `greenlet` 3.4.0→3.5.0, `idna` 3.11→3.13, `librt` 0.9.0→0.10.0, `markdown-it-py` 4.0.0→4.2.0, `packaging` 26.1→26.2 (re-aligned to dev floor), `pathspec` 1.0.4→1.1.1, `pip` 26.1→26.1.1, `playwright` 1.58.0→1.59.0, `ruff` 0.15.11→0.15.12, `types-requests` 2026.04.08→2026.05.03, `urllib3` 2.6.3→2.7.0, `zope.event` 6.1→6.2. `mando` and `astroid` deliberately held back at 0.7.1 / 4.0.4 — radon and pylint upper-bound them respectively (Audiobook-Manager /test Phase 6)

### Fixed

- **Book-detail modal renders blank on Brave Android — body lock + modal sizing belt-and-suspenders fix (Audiobook-Manager-n9x)**: tapping a book tile on Browse All in Brave on Pixel 10 Pro XL portrait opened only the dim `rgba(0,0,0,0.8)` backdrop with no card body — no gold border, no close `×`, no content. Tap anywhere closed the modal because every click target was the modal element itself (no children intercepting clicks). Diagnosed by deploying a debug-instrumented build that painted `.modal-content` `getBoundingClientRect` + computed-style snapshot to a fixed-position banner: with `body { position: fixed; top: 0; overflow: hidden; width: 100% }` from the prior `_lockBodyScroll`, the modal-content was rendering at `top=2251` in a `701`-px tall viewport — 1,550 px below the visible area, then clipped by body's overflow:hidden. Brave Android (Chromium-derived) treats `position: fixed` on body as creating a containing block for descendants' `position: fixed`, contrary to CSS spec; the modal's `height: 100%` therefore resolved against body's full content box (~5,000 px) instead of the viewport, and `align-items: center` placed the centered card far below the screen. Pre-existing bug — also reproducible on prod (v8.3.10.4); the zh-Hans listener was not affected because they live in My Library on Chrome iOS, where the cached `myLibraryBooks` data path triggers a different working render path. **Fix**: two complementary changes. (1) `library/web-v2/js/library.js::_lockBodyScroll()` simplified to set only `html, body { overflow: hidden }` (no `position: fixed`, no save/restore scrollY, no body shift) — body now keeps its normal containing-block behavior so the modal's `position: fixed` resolves against the viewport as the spec intends. (2) `library/web-v2/css/modals.css::.modal { width: 100vw; height: 100vh; height: 100dvh }` (was `width/height: 100%`) — viewport units sidestep the containing-block question entirely so even if a future regression introduces a containing-block ancestor, modal sizing stays viewport-anchored. Diagnostic banner data captured before fix: `top=2251 height=459 left=20 vh=701 body.position=fixed body.top=0px body.overflow=hidden isCompact=true display=flex visibility=visible opacity≈0.3 transform=matrix(0.965,...,0.965)` (mid-`fadeScaleIn`-animation snapshot). Round-7 of the v8.3.10.5 staged release
- **`stream-translate-worker.py` claim ordering now prefers the player's active chapter within each priority tier**: pre-fix `claim_next_segment()` ordered by `(priority ASC, chapter_index ASC, segment_index ASC)`, so when the player advanced from chapter N to N+1 mid-book and both chapters had P0 pending rows, the worker kept claiming chapter N until it drained — leaving the user buffering on chapter N+1 for the duration of the older chapter's drain. Reproduced live on prod 2026-05-04 ~21:00 CDT (book 115056 / `All The Light We Cannot See`, zh-Hans, chapter 6 had 43 P0 pending segments while worker was still grinding 12 P0 pending segments in chapter 5; user saw `0/6` spinner with `active_chapter=6` for ~10 minutes despite worker producing one segment every ~10 sec). Fix: claim query's `ORDER BY` now inserts a tier between `priority ASC` and `chapter_index ASC` that prefers rows whose `chapter_index` matches the most-recent `streaming_sessions.active_chapter` for the same `(audiobook_id, locale)` (the row's existing `LEFT JOIN streaming_sessions sess` already brings `sess.active_chapter` into scope — no schema, API, or client change). The 3-tier P0/P1/P2 priority semantics from `handle_seek_impl` are preserved unchanged; the new tier only breaks ties WITHIN priority. Effectively makes the "active chapter wins" behavior that existing seek-driven reprioritization already produced indirectly the default for ANY chapter advance — including the v8.3.10 `translatedEntries`-end handoff path which goes through `POST /api/translate/stream` (NOT `/api/translate/seek`) and therefore never triggered the previous reprioritization. Regression tests in `library/tests/test_stream_translate_worker_priority.py` cover: active-chapter wins within tier, priority is still respected (P0 non-active still beats P1 active), back-compat when no session row exists, segment_index ASC ordering inside active chapter
- **Session grace period bumped 30 → 120 minutes to stop silent `PUT /api/position` 401s mid-listen**: `library/auth/models.py::Session.is_stale()` defaulted to `grace_minutes=30`, but audio streams (`/streaming-audio/*`, `/audio/*`) bypass `/api/*` and never refresh `last_seen` — a 30-minute listening session was guaranteed to expire the user's session before the next position-save, dropping their progress on the floor. New `Session.DEFAULT_GRACE_MINUTES = 120` constant is the single source of truth; `auth.py::get_current_user`, `maintenance_scheduler.py::run_auth_cleanup`, and `auth_cleanup.py::_cleanup_stale_sessions` all switched to the default (no explicit `grace_minutes=` kwargs). 5 new tests in `library/tests/test_session_grace_period.py` pin the value (119min not stale, 121min stale, persistent never stale, explicit override still works); existing `test_auth_cleanup_task.py` and `test_maintenance_scheduler_coverage.py` updated to assert call without `grace_minutes=` kwargs (Audiobook-Manager /test Phase 5d)
- **Session-expired 401 from `PUT /api/position` now surfaces a one-time toast instead of being silent**: `library/web-v2/js/shell.js::savePositionToAPI()` previously logged a `console.warn` on 401 and continued — the user had no idea their progress was no longer being saved. Now intercepts 401 specifically and routes through new helpers `_showSessionExpiredToast()` (5-minute suppression to avoid spam during a long stale-session run) and `_showShellToast()` (mirrors `library.js::showToast` pattern using a dedicated `#toast-container` div). Audio playback continues unimpeded — only progress persistence is affected, and the user gets a clear "Your session expired — sign in again to keep your progress saved." prompt. `library/web-v2/shell.html` now loads `css/notifications.css` and includes a shell-level `#toast-container` element (iframe content pages keep their own); `library/locales/en.json` + `library/locales/zh-Hans.json` add the new `shell.sessionExpired` translation key (Audiobook-Manager /test Phase 5d)
- **Proxy CORS headers no longer ship `Allow-Origin: *` without `Allow-Credentials: true`**: `library/web-v2/proxy_server.py::do_OPTIONS` and `_send_cover_response` emitted only `Access-Control-Allow-Origin`, but every web-UI fetch uses `credentials: "include"` to ride the session cookie — browsers require `Access-Control-Allow-Credentials: true` to expose the response, AND reject `Allow-Origin: *` alongside `Allow-Credentials: true` per the CORS spec. New `_resolve_cors_origin()` echoes the request `Origin` header instead of `*` when credentials are in scope (spec-compliant), `_send_cors_headers()` emits all three required headers together (`Allow-Origin`, `Allow-Credentials: true`, `Vary: Origin`), and a 7-test `TestCorsHeaders` class in `library/tests/test_proxy_headers.py` pins the contract (wildcard echoed, no wildcard with credentials, all three headers present). Existing `test_cors_preflight_response` still passes because no Origin header → wildcard preserved (non-browser caller path) (Audiobook-Manager /test Phase 5d)
- **`cryptography` 47.0.0 → 48.0.0 + `pyopenssl` 26.1.0 → 26.2.0**: `library/requirements.txt` bumped to address the Phase 5b "1 release behind latest" warning. `pyopenssl` had to bump alongside since 26.1.0 capped `cryptography<48`; 26.2.0 supports `cryptography>=46,<49`. `pip check` reports no broken requirements (Audiobook-Manager /test Phase 5b)
- **`zope.interface` venv-installed 8.3 upgraded to match the `>=8.4` floor pin** in `library/requirements-dev.txt`. No requirements file change — pin was already correct, drift was venv-only and resolved with `pip install --upgrade zope.interface` (Audiobook-Manager /test Phase 5b)
- **External `cloudflared-test`/`cloudflared-qa` systemd units fixed**: `StartLimitIntervalSec=300` and `StartLimitBurst=5` were placed in `[Service]` instead of `[Unit]`, so systemd silently ignored them and the rate-limiting was never applied. Both unit files at `/etc/systemd/system/cloudflared-{test,qa}.service` now have the keys in `[Unit]`. `sudo systemd-analyze verify` now exits 0 with no output (was emitting `Unknown key 'StartLimitIntervalSec' in section [Service], ignoring.`). Tunnels remained `Active: active (running)` throughout — `daemon-reload` was sufficient. NOTE: external host files only, not in the project repo (Audiobook-Manager /test Phase 5d)
- **ResourceWarnings on unclosed file/sqlite3 handles in tests reduced from 50+ to 38**: 7 file-serving tests now wrap responses in `try/finally: resp.close()` so Flask's `send_file` BufferedReaders release before pytest GC fires (`test_audio_path_resolution.py`, `test_audiobooks_extended.py`, `test_streaming_mse_route.py`, `test_subtitles_coverage.py`, `test_translated_audio.py`); `test_user_settings.py` now closes its `AuthDatabase` instances in fixture teardown; `test_proxy_server.py` defensively closes `HTTPError` mocks. Production code: `proxy_server.py::proxy_to_api` now closes the upstream `HTTPError`'s `fp` in a `finally` block (was leaking on every 4xx/5xx upstream); `_subprocess.py::run_with_progress` closes `Popen.stdout`/`stderr` PIPE streams in `finally`; `websocket.py::_poll_loop` wraps the `sqlite3.Connection` in `try/finally`. `conftest.py::flask_app` now runs `gc.collect()` at session teardown so module-level Flask blueprint state releases deterministically. Remaining 38 warnings are inherent to test fixtures that call `create_app()` themselves and re-initialize 12+ blueprints' module-level `_db_path` globals; cleaning those up requires a project-scope refactor of `init_*_routes` to register `teardown_appcontext` callbacks (out of scope for this audit) (Audiobook-Manager /test Phase 4a)
- **Translation-monitor GPU health check is no longer a stub — pessimistic by default**: `library/translation_monitor/probe.py::probe_gpu_instance_health()` previously returned `{"providers": {}, "any_healthy": True, "stub": True}` regardless of actual provider state, so the operator-facing `gpu=stub` log line carried no real signal and the 2026-05-04 incident saw a worker that was alive but starving the user's chapter while the monitor reported "ok". New canonical helper `library/localization/gpu_health.py::probe_all_streaming_providers()` performs an HTTP GET against each configured provider's `/v2/<endpoint>/health` (RunPod and Vast.ai serverless, both via existing `AUDIOBOOKS_RUNPOD_*` / `AUDIOBOOKS_VASTAI_SERVERLESS_*` env vars), with a 3-second timeout per provider and `urllib.error.URLError` / `TimeoutError` / `ValueError` swallowed to ready=0. The monitor's `probe_gpu_instance_health()` now calls the canonical helper, transforms the list-shape into the existing dict-keyed-by-name contract (`{providers: {runpod: {healthy, ready, endpoint}, ...}, any_healthy, stub: False}`), and writes a `gpu_probe_failed` event to `translation_monitor_events` on unexpected exceptions. Pessimistic semantics: `any_healthy` is False when no provider is configured or every probe returned 0 ready workers — the pre-fix optimistic True is the deeper bug that masked the 2026-05-04 incident. The same canonical helper is also wired into `library/backend/api_modular/streaming_translate.py::_probe_stt_warmth()` (replacing its inline `_probe_one` closure) so the API and the timer-driven monitor share one provider-discovery path — per the project's "Single Canonical Source — No Duplication" rule. The 60-second cache + `(cold, ready, providers)` tuple shape on the API side is preserved unchanged. 10 new unit tests in `library/tests/test_gpu_health.py` cover all four provider-config scenarios (none / RunPod-only / Vast.ai-only / both) plus pessimistic any_healthy semantics, with `urllib.request.urlopen` mocked so no real RunPod/Vast.ai traffic is generated; existing 17-test `library/tests/test_provider_agnostic.py` re-validates the API contract; 3 new tests in `test_translation_monitor.py` pin the no-stub behaviour. Caused the 2026-05-04 prod incident to go un-escalated for ~10 minutes while the monitor logged `gpu=stub` per pass with no other action
- **Translation monitor now emails the operator on chapter-starvation alerts**: pre-fix `alert_old_live_segments()` wrote one `live_age_alert` event per stale segment to `translation_monitor_events` and that was it — no human ever looked at the table during the 2026-05-04 incident, so chapter-6 segments backed up for 10+ minutes while the worker ground through chapter 5 with the alerts piling up unread. New `library/translation_monitor/notify.py::send_chapter_starvation_alert()` delivers a plain-text email per `(audiobook, monitor pass)` group via the existing SMTP env contract (`SMTP_HOST`/`SMTP_PORT`/`SMTP_USER`/`SMTP_PASS`/`SMTP_FROM`); recipient is `ADMIN_EMAIL` (the existing convention also used by `auth_email.py::admin_email`) with a `SMTP_FROM` fallback so a configured SMTP block alone is enough to receive alerts — no new env var introduced. The body lists the audiobook ID + title, locale, the player's current `active_chapter` from `streaming_sessions`, the chapters where stuck segments live, the count, and the oldest stale-segment age; when `active_chapter` is ahead of every stuck chapter the body explicitly flags "chapter-advance starvation" so the operator immediately knows it's the same class of bug the v8.3.10.5 worker fix addresses. Idempotent within a 60-minute cooldown via a new `live_age_alert_emailed` event type added to `translation_monitor.events.ALLOWED_EVENT_TYPES` — the cooldown is enforced via the audit table, not in-memory state, so it survives the timer-driven oneshot's process exit. SMTP failures (`smtplib.SMTPException`, `OSError`) are caught and logged; the monitor tick still exits 0 so a transient mail outage cannot crash the timer. `scripts/translation-monitor-live.py` calls into the new helper after `alert_old_live_segments()`, grouping returned segment IDs by `audiobook_id` so a single book with N stuck segments produces one email, not N. `etc/audiobooks.conf.example` updated to document `ADMIN_EMAIL` as the operator-alert recipient. 18 new tests in `library/tests/test_translation_monitor_notify.py` cover recipient resolution (3 cases), cooldown idempotency (4 cases), context gathering, body assembly, SMTP failure handling, and end-to-end success — all with `smtplib.SMTP` mocked so no real mail is sent
- **`library/locales/zh-Hans.json` curly-quote literals escaped to prevent JSON parse failure**: two keys added in Phase 5d (`help.sessionExpiredTitle` and `help.sessionExpiredDesc`) contained unescaped Unicode curly-quote characters (`"` / `"`) inside JSON string values — valid JSON but Python's `json.loads` (and the browser's `JSON.parse`) raised `SyntaxError` on the `"` character embedded mid-value because it was identical to the string-closing delimiter in some parser paths. Replaced with `\"` ASCII escaped double-quotes so both keys parse correctly in all conformant JSON parsers. Caught during pytest collection when `i18n.py` attempted to load the locale file and aborted on the malformed value (Audiobook-Manager /test Phase 4a round-3)
- **`library/translation_monitor` package switched from absolute to relative imports**: `__init__.py`, `notify.py`, and `probe.py` used `from translation_monitor.X import …` — absolute imports that require `library/` (the package's parent) to be on `sys.path`. Under the installed app's `sys.path` layout (maintenance scheduler, API worker) the parent IS on `sys.path`, but pytest's collection path adds `library/translation_monitor/` directly, making `translation_monitor` an unresolvable top-level name and blocking collection of all 31 test modules that import from the package. Converted all three files to relative imports (`from .X import …`) which resolve correctly regardless of which ancestor directory is the `sys.path` root. Caught during Phase 4a pytest collection sweep (Audiobook-Manager /test Phase 4a round-3)
- **`library/requirements-docker.txt` synced with `library/requirements.txt` for the round-1 `cryptography` 47→48 + `pyopenssl` 26.1→26.2 bumps**: round-1 raised the floors on the native side to address `CVE-2026-39892` (cryptography), `CVE-2026-27448`, and `CVE-2026-27459` (pyopenssl), but `requirements-docker.txt` was missed. Verified with a clean `docker buildx build --load` of `Dockerfile`: pre-fix the image installed `cryptography 47.0.0 + pyOpenSSL 26.1.0`, post-fix `cryptography 48.0.0 + pyOpenSSL 26.2.0`. Docker users were on the same CVE exposure as the pre-round-1 native install. Caught during Phase 9c Docker-validation cross-reference (Audiobook-Manager /test Phase 9c)
- **`docker-compose.yml` image tag synced from stale `8.3.10` to `8.3.10.5`**: the compose file's `image: ghcr.io/theboscoclub/audiobook-manager:8.3.10` line was last bumped at the v8.3.10 release and missed every patch since (8.3.10.1 → 8.3.10.5). Historical pattern (verified via `git log -p`) tracks every patch version exactly — the drift was a release-process slip, not an intentional minor-floor pin. Caught during Phase 9c Docker-validation cross-reference (Audiobook-Manager /test Phase 9c)
- **`Dockerfile` `ARG APP_VERSION` default synced from stale `8.3.10.4` to `8.3.10.5`**: CI builds pass `--build-arg APP_VERSION=$(cat VERSION)` so the published image LABEL is always correct, but the in-source default was still pointing at the previous patch. Local `docker build` without `--build-arg` would produce an image labelled with the wrong version. Caught during Phase 9c Docker-validation cross-reference (Audiobook-Manager /test Phase 9c)

## [8.3.10.4] - 2026-05-03

### Fixed

- **Audio routes resolve stored DB paths against local `AUDIOBOOKS_LIBRARY`**: Added `resolve_local_audio_path()` in `library/backend/api_modular/_audio_paths.py` (extracted as a shared helper) and applied it at `/api/stream/<id>` (`stream_audiobook`), `/api/download/<id>` (`download_audiobook`), and `/api/audiobooks/<id>/chapters` (`get_audiobook_chapters`). Previously these endpoints called `Path(row["file_path"]).exists()` literally, so non-prod installs whose `AUDIOBOOKS_LIBRARY` differed from the path captured at scan time would 404 every English single-stream play, download, and chapter request — breaking QA-cycle smoke tests for English-content player features. The helper tries the stored path first (identity case) then rebases the relative subpath after the canonical `Library/` segment under the local `AUDIOBOOKS_LIBRARY` root, with `..` traversal defense. Extended to the supplement download endpoint (`/api/supplements/<id>/download`), the subtitle generation endpoints (`/api/subtitles/generate` and `/api/user/subtitles/request`), and the absolute-`vtt_path` branch of the chapter-subtitle serving endpoint — all four had the same dev/QA 404 because they read DB-stored absolute paths literally; sibling helper `resolve_local_supplement_path()` anchored at the canonical `Supplements/` segment / `AUDIOBOOKS_SUPPLEMENTS` env var. Helper and tests contain no operator-specific path literals — production-parity is preserved by keeping DB rows identical across environments and resolving locally at request time. 20 unit + integration tests in `library/tests/test_audio_path_resolution.py` (Audiobook-Manager-h3z)
- **`_audio_paths.py` defaults sourced from `library/config.py`**: rolled into the staged release. The original helper hardcoded `"/srv/audiobooks/Library"` / `"/srv/audiobooks/Supplements"` as fallback constants, which tripped `test_library_python_files_no_hardcoded_paths` and violated the project's no-hardcoded-paths rule (the canonical defaults already live in `library/config.py`). The helper now imports `AUDIOBOOKS_LIBRARY` / `AUDIOBOOKS_SUPPLEMENTS` from `config` so there is exactly one source of truth for the canonical defaults; the runtime env-var-at-request behaviour is preserved. Two regression tests in `test_audio_path_resolution.py` updated to assert the helper's `DEFAULT_*` constants equal `config.py`'s values rather than hardcoding `/srv/audiobooks` (the original hardcode would mis-fire whenever `config.py` resolves to a non-default root, e.g. dev mode). Discovered by /test --vm audit
- **`test_subtitle_user_request_resolves_foreign_db_path` re-inits subtitles `_db_path` against session DB**: in full-suite ordering, an earlier test fixture (auth lifecycle) re-binds `subtitles._db_path` to its own per-test tmpdir DB; that DB is gone by the time this test runs, so `_get_db()` raises `sqlite3.OperationalError: unable to open database file`. Test now calls `init_subtitles_routes(db_path, …)` against the session-scoped `flask_app`'s DB before issuing the request. Discovered by /test --vm audit
- **`test_api_mocked.py` stream tests mock `resolve_local_audio_path` helper**: the existing `test_stream_webm_format_remux` and `test_stream_webm_format_non_opus_ignored` pre-existing tests inserted DB rows with synthetic paths (`/test/path/webm_test.opus`) and patched `audiobooks.Path` to fool the on-disk existence check. The new helper lives in `_audio_paths.py` (its own module-private `Path`), so the patches no longer reach it and both tests began returning 404 instead of the asserted (200, 500). Each test now also patches `audiobooks.resolve_local_audio_path` to return the same mocked Path, restoring the original webm-remux exception-path coverage. Discovered by /test --vm audit
- **`docs/TROUBLESHOOTING.md` operator-hostname scrub**: removed the four operator-specific hostnames (production, QA, dev and test) from the `:80` redirect rationale section and replaced with a generic "deployments that front the app with a Cloudflare Tunnel" phrasing. `install.sh` UFW-reconcile comment likewise scrubbed (the dev Docker-stack hostname → "Docker-stack hostname"). Per the agnostic-repo rule (no operator-specific hostnames in tracked files); discovered by /test --vm audit
- **`resolve_local_audio_path()` expands `${VAR}` references in env values**: the helper read `os.environ.get("AUDIOBOOKS_LIBRARY", default)` directly, but systemd's `EnvironmentFile=` directive does NOT perform shell expansion. With the default `audiobooks.conf` (`AUDIOBOOKS_LIBRARY="${AUDIOBOOKS_DATA}/Library"`), the gunicorn worker received the literal string `"${AUDIOBOOKS_DATA}/Library"`, the rebased candidate became `${AUDIOBOOKS_DATA}/Library/<rel>`, that path obviously didn't exist on disk, and `/api/stream/<id>` returned `{"error":"File not found on disk"}` — the very 404 the helper was meant to fix. Helper now runs the env value through `os.path.expandvars()` so the standard install convention resolves correctly. Caught only by the live VM rebase test (`/api/stream/<id>` against a synthetic foreign DB row through `testlib`'s Cloudflare path) — unit tests had used `monkeypatch.setenv("AUDIOBOOKS_LIBRARY", str(env_b_root))`, which seeded an already-expanded absolute path. New regression test `test_rebase_expands_unexpanded_shell_vars_in_env_value` reproduces the systemd literal-string scenario explicitly. Discovered by /test --vm audit Phase 10a

## [8.3.10.3] - 2026-05-03

### Changed

- **Header chrome polish**: Replaced the featureless wireframe globe in `library/web-v2/shell.html` with the Phosphor `globe-hemisphere-west` SVG (MIT licence) — three stroked paths trace the Americas-hemisphere continent contours, so the icon now reads as Earth at the 16 px chrome size instead of an abstract circle. Restored the locale `<select>` to the Art Deco theme in `library/web-v2/css/i18n.css`: added `-moz-appearance: none` for Firefox parity with `-webkit-appearance: none`, supplied a custom gold inline-SVG dropdown chevron via `background-image` to replace the native arrow stripped by `appearance: none`, set `background` and `color` on `.locale-switcher select option` so the popped-open menu shows gold text on `--deco-charcoal` instead of OS-default white, and inherited the surrounding font family. Locked by `library/tests/test_header_styling.py` (5 tests). Source: Bosco screenshot 2026-05-03 — header showed default browser dropdown styling outside the Art Deco theme (Audiobook-Manager-bc0)

### Fixed

- **Play button silently broken on prod after v8.3.10.2 chapters-API wiring** (`Audiobook-Manager-8mm`, hot-patched via emergency revert): `library/web-v2/js/shell.js::ShellPlayer.playBook` issued `fetch('/api/audiobooks/<id>/chapters')` and called `_applyChapterButtonVisibility()` synchronously on the user-gesture stack BEFORE `await this.audio.play()`. The fetch's `.then()` microtask chain consumed the gesture activation, so `audio.play()` rejected with `NotAllowedError` on prod Chromium and the user saw "click play, nothing happens." Pre-existing comment in the same function (lines 545-547) explicitly warned about this exact pattern: "Cross-frame calls (iframe → parent) lose gesture activation if async operations (like API fetch) run first" — the v8.3.10.2 chapters wiring violated its own neighbour's contract. The 6ub chapter-skip-buttons feature is preserved by deferring both the chapters fetch and the visibility recompute into a `queueMicrotask` block that runs AFTER `audio.play()` resolves; chapter buttons light up one event-loop turn later than v8.3.10.2 attempted, but `audio.play()` keeps the gesture activation. Added `TestPlayBookGestureActivationOrder` (3 structural tests in `library/tests/test_chapter_nav_wiring.py`) so re-introducing async work between `audio.src` and `audio.play()` fails CI. Hot-patch trail: prod's `/opt/audiobooks/library/web-v2/js/shell.js` was reverted to the v8.3.10.1 sha `4df270fae9acedaf64cd60b63822a4a1262a5c5c` and cachebust bumped to `1777826705` across 13 web-v2 files — broken file preserved at `/opt/audiobooks/library/web-v2/js/shell.js.broken-8.3.10.2` for forensics. The new `/api/audiobooks/<id>/chapters` endpoint (server-side, issue 7bf) was unaffected by the regression and stayed live (Audiobook-Manager-8mm)
- **Audit-fix lint hygiene rolled into v8.3.10.3 staging**: `ruff format` reformatted 5 files surfaced by `/test --vm` (`library/tests/test_chapter_nav_wiring.py`, `library/tests/test_header_styling.py`, `library/tests/test_shell_js.py`, `.claude/diagnostics/browserstack_ios_repro.py`, `.claude/diagnostics/playwright_ios_repro.py`) — newly-added 8mm + bc0 regression tests landed without final formatter pass. `markdownlint` cleaned `AGENTS.md` (3× MD031 fenced-code blanks + 2× MD032 list blanks around `bash` blocks) and `CLAUDE.md` (MD012 trailing-blank lines). All 4989 tests still pass after format

## [8.3.10.2] - 2026-05-03

### Added

- **Chapter-list API endpoint**: New `GET /api/audiobooks/<id>/chapters` returns `{"chapters":[{"index","start_ms","end_ms","title?"}]}` derived from `ffprobe -show_chapters` against `audiobooks.file_path`, with per-worker `OrderedDict` LRU cache (cap 256) keyed by `(audiobook_id, file_mtime_ns)` so the cache invalidates automatically when the source file is replaced — unblocks the v8.3.10.1 client-side chapter-skip buttons on the English single-stream `/stream/<id>` path (~90% of library), `Cache-Control: public, max-age=86400` because chapter boundaries are immutable per file, `@auth_if_enabled` posture matches `/api/stream/<id>`. Reuses existing `library/localization/chapters.py::extract_chapters` (already used by `streaming_translate.py::_resolve_chapters`) as the single source of truth — only a thin adapter shapes the dataclasses to JSON and strips synthesized placeholder titles. Helper switched from truncation to rounding for the ms conversion (sub-ms shift, backward-compatible since downstream consumers divide by 1000.0) (Audiobook-Manager-7bf)

### Changed

### Fixed

- **Chapter-skip buttons now work on every playback path**: `library/web-v2/js/shell.js::ShellPlayer.playBook` fetches `/api/audiobooks/<id>/chapters` and reveals the `#sp-skip-back-chapter` / `#sp-skip-forward-chapter` controls whenever the response contains boundaries — covering the English single-stream `/stream/<id>` pathway that v8.3.10.1 had silently hidden the buttons on. The original v8.3.10.1 design only revealed the buttons for `streamingTranslate.isStreaming()` OR a populated `translatedEntries` array, leaving English audiobooks (the ~90% case) without any chapter-skip affordance — broken by-design rather than by-accident. New `_applyChapterButtonVisibility()` helper recomputes visibility after the async fetch resolves; `_skipBackChapter` and `_skipForwardChapter` consult `this.chapters` first (with the same 3-second double-tap-back UX from `Audiobook-Manager-9by`, now in milliseconds against `start_ms` / `end_ms`), falling through to the streaming MSE and `translatedEntries` paths so behaviour for those is unchanged. Reset of `this.chapters = []` at `playBook` entry prevents a previous book's boundaries from leaking into a new book before its fetch resolves. Stale-fetch guard re-checks `this.currentBook?.bookId === bookId` in both `.then` and `.catch` so a user switching books mid-fetch doesn't get the prior book's chapters applied. Source: Bosco's reaction post-v8.3.10.1 deploy ("It's insane to think that I did not intend for the FF/FB buttons and functionality to work regardless of locale") (Audiobook-Manager-6ub)
- **`upgrade.sh` Cloudflare cache purge no longer silently fails on every upgrade**: `purge_cloudflare_cache` was calling `audiobook-purge-cache` directly, but the script enforces `require_audiobooks_user` (added in `4bd9917d` for the audiobooks-owned config/DB security model) — every local and remote upgrade was emitting `error: audiobook-purge-cache must run as the audiobooks user. current: root (uid 0)` (remote) and `current: <deploy-user> (uid <uid>)` (local) and the CDN was never purged. Fix: (a) `command -v audiobook-purge-cache` discovery now precedes the project-tree fallback so the operator-mode invocation finds `/opt/audiobooks/scripts/audiobook-purge-cache` (audiobooks-readable adjacent libs/configs) instead of the project copy (operator-owned 0600 `config.env` unreadable after privilege drop); (b) the invocation is wrapped in `sudo -u audiobooks env CF_GLOBAL_API_KEY=… CF_AUTH_EMAIL=… CF_ZONE_ID=… "$purge_script"` so the dropped-privilege child has the credentials it needs (audiobooks user has no `~/.config/api-keys.env` of its own); (c) early-exit when sudo to audiobooks isn't available, with `current_user == "audiobooks"` short-circuit so install.sh's edge case doesn't double-sudo. Verified end-to-end: actual Cloudflare API returned `Cache purged successfully` after the patch. Regression-guarded by 7 new tests in `library/tests/test_upgrade_purge_cache_user_gate.py`
- **`upgrade.sh` audit/cleanup no longer false-flags the `/usr/local/lib/audiobooks` compat symlink as a "legacy install directory"**: `install.sh` deliberately creates `/usr/local/lib/audiobooks → ${APP_DIR}/lib` as a backward-compat symlink for any scripts that still reference the old path, but the post-upgrade `audit_and_cleanup` step used `[[ -d "/usr/local/lib/audiobooks" ]]` (which follows symlinks) and warned `WARNING: Legacy install directory /usr/local/lib/audiobooks still exists` on every successful upgrade. Fixed by adding a `[[ -L ... ]]` test that precedes the `-d` test: a symlink resolving via `readlink -f` to either `${target}/lib` or `/opt/audiobooks/lib` is the expected compat shim and reports `Legacy compat symlink OK (→ …)`; only a real directory or a symlink pointing somewhere unexpected raises a warning

## [8.3.10.1] - 2026-05-02

### Security

- **`pip` upgraded `26.0.1` → `26.1` to resolve `CVE-2026-3219`** in the project venv. Verified clean with `pip-audit --skip-editable` returning "No known vulnerabilities found"
- **Rolled in 7 Dependabot version-bump PRs** (`#37`–`#43`) as direct version-bump edits in this release rather than separate merge commits, since the staged-release branch is locally ahead of `origin/main`. PRs closed as `superseded by direct version bump in v8.3.10.1`. Bumps:
  - `library/requirements.txt` + `library/requirements-docker.txt`: `werkzeug>=3.1.6 → >=3.1.8`, `edge-tts>=7.0.0 → >=7.2.8`
  - `library/requirements-dev.txt`: `mypy>=1.18.0 → >=1.20.2`, `packaging>=26.1 → >=26.2`, `zope.interface>=8.3 → >=8.4`
  - `Dockerfile`: `python:3.14-slim` digest pin refreshed `3989a23 → 5b3879b6f3cb77e712644d50262d05a7c146b7312d784a18eff7ff5462e77033` (eliminates 0 CRIT / 6 HIGH residual python base CVEs vs the previous digest — see Dockerfile comment)
  - `.github/workflows/ci.yml`: `actions/setup-node@4.4.0 → 6.4.0` (digest `48b55a011bda9f5d6aeb4c2d9c7362e8dae4041e`)

### Fixed

- **Two pre-existing Py2-style `except A, B:` clauses silently swallowing the wrong exception**: `library/translation_monitor/db.py:41` and `library/backend/api_modular/collections.py:345` used the Py2 syntax `except ImportError, AttributeError:` which Python 3 parses as `except ImportError as AttributeError:` — i.e., it only catches `ImportError` and rebinds it to a variable named `AttributeError`. `AttributeError` was never actually being caught. Converted both to `except (ImportError, AttributeError):`. Caught by the `test_no_py2_except_comma_regression` regression test during the /test Phase 6 audit
- **`# noqa: SXXX` annotations were on the wrong lines** in 36 subprocess and SQL-construction sites across `library/backend/api_modular/*`, `library/scanner/`, `library/scripts/`, `scripts/`, and 2 server bind sites — ruff requires the suppression on the line where the violation is reported (the f-string or `0.0.0.0` literal), not on the trailing args/closing-bracket line. Migrated 23 `S608` (SQL f-string), 10 `S607` (subprocess partial-path), 2 `S104` (0.0.0.0 bind), 2 `S310` (urllib URL), 1 `S606` (os.execvp), 1 `S311` (random for load-balancing), and 1 `S108` (`/tmp` path) to their correct violation lines
- **mypy `[misc]` error**: `library/tests/test_translation_monitor.py::db` fixture used `-> sqlite3.Connection` return type but `yield`s a connection — now correctly typed as `Generator[sqlite3.Connection, None, None]`

### Changed

- **`audiobook-redirect.service` now documents the design choice not to bind port 80** (`/test` Phase 4b finding): added a `[Unit]` block comment in `systemd/audiobook-redirect.service` plus a new "Why HTTP redirect listens on 8080/8081, not port 80" subsection in `docs/TROUBLESHOOTING.md` § 2. Production reaches the host via Cloudflare Tunnel (`cloudflared` connects outbound and forwards to the configured ports) — the host never publicly exposes :80, so a redirect there serves no real visitors. Granting `CAP_NET_BIND_SERVICE` to the unprivileged `audiobooks` service account would weaken the systemd hardening posture (`NoNewPrivileges=yes`, `ProtectSystem=strict`, `ProtectHome=yes`, `PrivateTmp=yes`). The 8081 port seen on prod is a `/etc/audiobooks/audiobooks.conf` override (8080 is taken by Caddy on that host); project default in `lib/audiobook-config.sh` and `library/config.py` remains 8080
- **103 Python source files re-formatted** by `ruff format` to project canonical style (no semantic changes)
- **3 shell scripts re-formatted** by `shfmt -w`: `upgrade.sh`, `install.sh`, `data-migrations/010_backfill_chapter_translations_audio.sh`
- **`cbor2` upgraded `5.9.0` → `6.0.1`** (still satisfies the `>=5.9.0` pin in `library/requirements.txt` documenting `CVE-2026-26209`)
- **ESLint warnings reduced from 113 → 0** across 17 files in `library/web-v2/js/`:
  - 91 `no-unused-vars` catch-block parameters dropped (modern JS optional catch binding: `catch (e)` → `catch` where `e` was unused)
  - 16 `no-empty` empty catch bodies annotated with `/* ignored */` to communicate intentional swallowing
  - 6 `preserve-caught-error` violations in `library/web-v2/js/webauthn.js` fixed by adding `, { cause: e }` to all `throw new Error(...)` rethrows in the registration and authentication catch blocks (preserves the original WebAuthn error chain for debugging)
  - Cross-file global declarations (e.g., `api`, `formatDateTime`, `pollOperation`, `SessionPersistence`) annotated with `// eslint-disable-next-line no-unused-vars` — these are declared in one file and consumed in others via the `globals` allowlist in `eslint.config.js`, but ESLint with `sourceType: "script"` cannot see cross-file references and falsely flagged the owning declarations

- **'Forthcoming' navigation button on `help.html`** (`Audiobook-Manager-u5f`): new compact nav link inserted between the existing 'About' button and 'Suggestions' button in `library/web-v2/help.html`'s `.help-header-actions` row, linking to the in-page `#roadmap` anchor. Quick-nav alternative to the verbose 'Coming soon to your local branch library' link that already exists at the end of the row (kept for backward compatibility). i18n: `help.forthcoming` / `help.title.forthcoming` added to `en.json` and curated zh-Hans translations to `zh-Hans.json` per `feedback_in_app_docs_i18n_parity.md` (即将推出 / 跳转到即将推出的内容). Source: Bosco request 2026-05-02

- **Chapter-level skip buttons in the player bar** (`Audiobook-Manager-9by`): two new buttons flanking the existing `±30s` controls, following the standard audiobook double-tap pattern (Apple Books, Audible, Pocket Casts):
  - `⏮` **Skip back to start of chapter** — tap mid-chapter restarts the current chapter (`audio.currentTime = 0`); tap within `RESTART_THRESHOLD_SEC` (3s) of chapter start jumps to the previous chapter instead
  - `⏭` **Skip forward to next chapter** — single tap jumps to the start of the next chapter
  - Buttons are `display:none` in `library/web-v2/shell.html` and revealed in `ShellPlayer::playBook` only when chapter boundaries are explicit (streaming MSE OR `translatedEntries` paths). The English single-stream path (`/stream/{id}`) has no client-side chapter info, so the buttons stay hidden — avoids exposing non-functional controls
  - Three integration paths handled: streaming MSE (routes through new `window.streamingTranslate.jumpToChapter(idx)` slow-path POST + `enterBuffering`), legacy `translatedEntries` (decrements/increments `translatedChapterIdx` and swaps `audio.src`), and end-of-`translatedEntries` skip-forward (hands off to `streamingTranslate.check(bookId, locale, nextChapter)` mirroring the v8.3.10.1 `ended`-handler logic so a book with sampler-tail + streaming-bulk doesn't dead-end)
  - New `streaming-translate.js` public API: `jumpToChapter(target)`, `getCurrentChapter()`, `getTotalChapters()`. `jumpToChapter` validates range (rejects `< 0`, rejects `>= totalChapters`), tears down the current MSE chain, clears preload state (stale `preloadedNextChapter` for `currentChapter+1` is wrong when user jumps to chapter 50), then POSTs `/translate/stream` with the target index and routes the response into `enterBuffering`
  - Refactor lock-in: `ShellPlayer::_loadTranslatedEntry(idx)` extracted from the previously-inline ended-handler chapter-advance code, now shared between `ended`-handler auto-advance, skip-forward, and skip-back-to-previous
  - i18n: new keys `player.skipBackChapterTitle` / `player.skipForwardChapterTitle` in both `en.json` and `zh-Hans.json` (curated translations per `feedback_in_app_docs_i18n_parity.md`, not DeepL fallback)
  - 17 new structural regression tests in `library/tests/test_chapter_nav_wiring.py` lock down the wiring (button ids, hidden-by-default, click handlers, public-API entry points, range validation, MSE teardown, preload clearing, i18n parity including a CJK-character-presence sanity check on zh-Hans values)
  - Surfaced during the v8.3.10 prod incident (2026-05-02): when the listener got stuck looping the last sampler chapter, there was no in-player way for them to jump past it. Chapter controls would have been the user-side recovery option — and are standard listener affordance regardless

### Fixed

- **`audiobook-translation-monitor-live.service` was being silently throttled by systemd StartLimit, dropping ~50% of its 30 s claim-reset/retry sweeps** (`Audiobook-Manager-oep`): the v8.3.10 GPU-pod monitoring tier ships two timer-driven services that watch for stuck/dead/failed claims — `audiobook-translation-monitor-live` (every 30 s) and `audiobook-translation-monitor-sampler` (every 5 min). The live tier had `StartLimitBurst=5 / StartLimitIntervalSec=300` — that's 1 start/min ceiling against a 2 starts/min timer, so the burst quota saturated at t≈150 s and the next 2-3 min of firings were silently blocked by systemd with `start-limit-hit`. Effect: the live-tier monitor was running ~5×/5 min instead of the intended 10×/5 min. `journalctl -u audiobook-translation-monitor-live` on prod 2026-05-02 showed continuous "Start request repeated too quickly" / "Failed with result start-limit-hit" stretches punctuated by single successful runs every ~5 min. Fix: bumped `StartLimitBurst` from 5 to 20 in `systemd/audiobook-translation-monitor-live.service`. 20 starts/300 s = 1 every 15 s, 4× headroom over the 30 s timer cadence; still enforces a runaway cap if the service entered a true fail-loop. `StartLimitIntervalSec=300` unchanged. Sampler tier untouched (its 5 min cadence in a 600 s limit window only fires 2 starts/window, well under `Burst=5`). Six new regression tests in `test_translation_monitor_systemd.py` parse both unit files and assert StartLimit budget ≥ timer cadence with margin, plus a runaway-cap upper bound and the global `IntervalSec≠0` guard from `feedback_systemd_startlimit.md`. Source: Bosco's question 'are the new services to watch for stuck, dead, or failed GPU pods working as expected in prod?' — answer was 'sampler yes, live no'

- **Book-detail modal landed outside the visible viewport on mobile when opened from a deep-scrolled main grid** (`Audiobook-Manager-v2z` — primary fix): Bosco reported on Brave Android (Pixel 10 XL Pro) that tapping a book cover from the main library grid opened the book-detail modal *below* the visible area — he had to scroll a screen-height to find it. Same modal opened correctly from "My Library" because that view typically opens at the top. The modal IS `position: fixed` in `modals.css` so it should viewport-overlay regardless of scroll, but Brave Android's dynamic bottom URL bar can resize the visual viewport mid-mount and the fixed modal lands in a position that's no longer visible. Fix: standard scroll-lock pattern — when the modal opens, freeze `body` at its current scroll position via `position: fixed; top: -<scrollY>px; overflow: hidden; width: 100%;` and restore on close. Two new static helpers `AudiobookLibraryV2._lockBodyScroll` / `_unlockBodyScrollIfLocked` handle the freeze/restore. Idempotent via a `data-modal-scroll-lock` body attribute (second lock call is a no-op so a modal-replace sequence doesn't double-save the lock position). `showBookDetail` calls lock when mounting the modal; both close paths (backdrop click + close button) call unlock; the existing-modal-cleanup at the top of `showBookDetail` also calls unlock so a new lock saves the user's real scrollY instead of the already-frozen 0. 7 structural regression tests in `test_modal_scroll_lock_wiring.py` lock the wiring (helpers exist, idempotency guard, ordering, restore behaviour, scrollTo:auto)

- **Mobile library view: redundant top pagination pushed first book card further below the fold** (`Audiobook-Manager-v2z` — partial fix): the `#top-pagination` block above the books grid duplicated the pagination already present at the page footer (`.pagination-section`). On mobile / small-tablet viewports this added ~53 px to an already-tall pre-grid stack (header + filters + results-info ≈ 730 px on 500 px-wide measurement), making users scroll further before reaching any book card. Hidden on `max-width: 768 px` via CSS-only rule in `library/web-v2/css/responsive.css`. Bottom pagination remains for navigation on all viewports. Note: this is the easily-confirmed slice of the broader v2z report; the underlying "centered with empty space before/after" symptom Bosco described couldn't be fully reproduced on the headless test browser (which enforces a 500 px minimum width, above the existing 480 px breakpoint that does the heavier compaction). v2z stays open as a follow-up pending a screenshot from his iPhone showing the specific dead-zone

- **Library Collections — fiction/non-fiction/subgenre/era classifications were mixed up** (`Audiobook-Manager-lpq`):
  - **Genre buckets**: `library/backend/api_modular/collections.py` had only 6 entries in `FICTION_GENRES` and 7 in `NONFICTION_GENRES` — the 13 canonical display names from `scanner/metadata_utils.py::GENRE_DISPLAY_NAMES`. The bulk-import path in `backend/import_to_db.py` preserves *raw Audible category names* verbatim (`"Literature & Fiction"`, `"Politics & Social Sciences"`, `"Religion & Spirituality"`, etc.), so most of the actual genre names in the prod DB weren't in either list. The `_classify_genre_children` else-branch defaulted everything to fiction, mixing 78 books of `"Politics & Social Sciences"` and 43 of `"Social Sciences"` into the Fiction bucket. Expanded both sets to cover the high-volume raw Audible names (Fiction: ~30 entries, Non-fiction: ~35 entries, no overlap). Added a `categorize_genre` keyword fallback for genres still in neither list — names matching non-fiction keywords (autobiography/biography/history/science/cooking/etc.) route to non-fiction; everything else stays fiction
  - **Eras backfill**: only 16 of 1,867 books on prod 2026-05-02 had any `audiobook_eras` row, despite `published_year` being populated for all 1,867. The bulk-import path inserts era rows from `book.get("eras", [])` only — empty for books where the importer didn't pre-compute eras. Scanner-direct path (`utils/db_helpers.py::insert_audiobook`) does compute eras via `determine_literary_era`, but most books came through bulk import. New data migration `data-migrations/011_backfill_audiobook_eras.sh` (MIN_VERSION 8.3.10.1) maps each book's `published_year` to the canonical era bucket using the same `<1800 / <1900 / <1950 / <2000 / <2010 / <2020 / 2020+` thresholds as `determine_literary_era`. Idempotent (skips books already with an era row). Auto-runs via `upgrade.sh::apply_data_migrations` and `install.sh` data-migrations loop on next deploy
  - 8 new regression tests in `TestGenreClassification` (high-volume Audible nonfiction/fiction set membership, `categorize_genre` fallback bucketing) plus the existing 5 generic tests. All 13 pass

- **Conversion Progress card showed 306% complete (5,829 in library / 1,901 sources)** (`Audiobook-Manager-94p`): `_count_opus_files` in `library/backend/api_modular/utilities_conversion.py` and `_collect_checksum_files` in `library/backend/api_modular/utilities_ops/hashing.py` both used `library_dir.rglob("*.opus")` recursively, which picked up every `.opus` file in the tree — including per-chapter translation artifacts under `Library/{Author}/{Book}/translated/{Book}.ch{NNN}.zh-Hans.opus`. Prod 2026-05-02 had 1,867 canonical book files at depth 7 + 3,962 chapter translation files at depth 8 = 5,829 total counted as "in library" against 1,901 source AAXC files = 306% "complete". Both functions now exclude any path with `translated` as a directory component (`f.parts` check, exact directory match — books with "Translated" in their title aren't accidentally excluded). Added `TestCountOpusFiles` (5 cases) + `TestCollectChecksumFilesExclusions` regression guards covering: canonical-only counting, 50-chapter `translated/` subdir exclusion, `.cover.opus` exclusion, the "Translated" book-title defensive case, and missing-directory zero-return. Source: Bosco screenshot 2026-05-02 — back-office Conversion Progress dashboard

- **`user_listening_history` rows ballooned because every 5-second position save created a fresh row** (`Audiobook-Manager-e62`): `library/backend/api_modular/position_sync.py::_update_listening_history` sets `session.ended_at = now` on every position save during active playback. The previous `ListeningHistoryRepository.get_open_session` predicate `WHERE ended_at IS NULL` then matched zero rows on the next save, triggering a fresh `INSERT INTO user_listening_history`. Result on prod 2026-05-02: `A Dirty Job` had 3,671 history rows, `The Long Fall` 1,102 rows — the back-office TOP LISTENED card surfaced these as listen counts (3671 ≈ ~5h continuous playback × 12 saves/min × 60 min). Widened the predicate to `ended_at IS NULL OR ended_at > now - 30 minutes` with a new `SESSION_IDLE_TIMEOUT_MINUTES = 30` class constant. Continuous activity within the idle window reuses the same row (UPDATE-only path); 30+ min idle creates a new session. SQL gotcha: stored `ended_at` values come from Python's `datetime.now()` (local time), while SQLite's `datetime('now')` is UTC, so the query uses `datetime('now', 'localtime', '-30 minutes')` to align — without `'localtime'` the comparison is off by the local-vs-UTC offset (~5h CDT) and the window never matches. New regression test `test_get_open_session_extends_within_idle_window` locks in the buggy-mutation simulation. Existing inflated rows on prod's auth.db are NOT auto-repaired by this commit (auth.db is SQLCipher-encrypted, needs separate tooling); the code fix stops the bleed and data repair will follow as a separate one-shot tool

- **`streaming_sessions.state` was perpetually stuck at `'buffering'` for every active session** despite the column existing in the schema and being filtered for `'streaming'` in WHERE clauses elsewhere — no code path in `library/backend/api_modular/streaming_translate.py` ever wrote `state = 'streaming'`. Surfaced during the v8.3.10 prod incident on 2026-05-02 when operators inspecting `streaming_sessions` saw `state='buffering'` for every book the listener was actually listening to (chapters 0–6 fully cached, MSE pipeline streaming, but the table claimed buffering). New `_mark_session_streaming(db, audiobook_id, locale)` helper performs the idempotent `'buffering' → 'streaming'` transition, called from two sites: (1) `_fully_cached_response` — when the active chapter is fully cached the player will start playing immediately, (2) the `'buffering'` response branch of `request_streaming_translation` when the existing bitmap already has `>= BUFFER_THRESHOLD` (6) completed segments — the client will transition to STREAMING state on receipt regardless. `handle_seek` already correctly flips back to `'buffering'` on uncached seeks, so no additional cleanup needed. Cosmetic but observable: makes the table reflect reality during ops debugging. New regression test `test_session_state_flips_buffering_to_streaming_when_cached` in `TestRequestStreamingTranslation` locks in the transition

- **Scanner ingested `translated/` chapter artifacts as standalone audiobooks**, surfacing per-chapter translation files (e.g. `Cat's Cradle.ch003.zh-Hans.opus`) as bogus library cards in the main grid (`Audiobook-Manager-2sw`): `library/scanner/add_new_audiobooks.py::_collect_audio_files` and `library/scanner/scan_audiobooks.py::_collect_files_by_format` both did `library_dir.rglob(f"*{ext}")` over the full library tree without excluding `translated/` — every scan re-ingested chapter artifacts as fresh `audiobooks` rows. Prod 2026-05-03 had 128 phantom rows out of 1,869 canonical (6.4% pollution), all under `Library/{Author}/{Book}/translated/`, with author/duration/cover-icon synthesized from the artifact filename. Mirrors the `Audiobook-Manager-94p` pattern but on the write side. Both functions now exclude any file whose `Path.parts` contains `'translated'` (exact directory-component match — defensive against books literally titled "Translated"). Added defense-in-depth `file_path NOT LIKE '%/translated/%'` to `library/backend/api_modular/audiobooks.py::_build_filter_clauses` (`GET /api/audiobooks`) and to all four queries in `library/backend/api_modular/grouped.py` (`GET /api/audiobooks/grouped` — author-main, author-orphan, narrator-main, narrator-orphan). New idempotent data migration `data-migrations/012_purge_translated_chapter_rows.sh` (`MIN_VERSION="8.3.10.1"`) `DELETE`s any existing affected `audiobooks` rows on operator installs in a transaction with `PRAGMA foreign_keys = ON` so all 15 child-table FK CASCADEs fire correctly. 8 new regression tests in `library/tests/test_scanner.py` (`TestCollectAudioFilesExclusions` + `TestScanCollectFilesByFormatExclusions`) cover translated-subdir exclusion, the 50-chapter case, and the "book titled Translated" defensive case. Prod was cleaned mid-incident via direct DELETE (128 rows purged, FK cascade dropped 128 orphan `audiobook_genres` rows; backup at `/var/lib/audiobooks/backups/audiobooks-pre-translated-purge-20260503-091048.db`). Source: Bosco screenshot 2026-05-03 — main library grid showing `Cat's Cradle.ch000.zh-Hans` through `.ch013.zh-Hans` as separate cards

- **Newly-ingested audiobooks left `sha256_hash` NULL because the post-insert hook lost its hash-generation call in the modular utilities_ops refactor** (`Audiobook-Manager-f5e`, regression of commit `a62281369` 2026-01-14): `library/scanner/add_new_audiobooks.py::_run_post_insert_hooks` fans out to enrichment / verification / translation hooks after a successful insert, but the hash-generation hook was never re-wired when `utilities_ops` was split into the modular package. Operators had to manually click "Generate Hashes" in the back office (`POST /api/utilities/generate-hashes-async`) for every new book, and books missing hashes were vulnerable to the source-protection rule in `CLAUDE.md` that requires partial-MD5 verification before deletion. Added `library/scripts/generate_hashes.py::generate_hash_for_book(audiobook_id, db_path)` — a single-book extraction of the bulk worker's per-book logic — and call it from the post-insert hook with try/except wrapping (failure logged to stderr "Hash generation error (non-fatal)" — never blocks a successful insert). 5 new regression tests in `library/tests/test_add_new_audiobooks.py` (`TestHashAutoGeneration` + `TestGenerateHashForBook`) cover: hook fires for new ingests, failure is non-fatal, helper returns hash for existing rows, returns None for missing rows, returns None when underlying file is missing. Prod backlog of NULL-hash books still requires the manual bulk-trigger one-shot — code fix prevents new NULL-hash rows from accumulating

- **`/api/user/new-books` returned no `Cache-Control` header, allowing browsers to apply heuristic freshness to per-user marquee state** (`Audiobook-Manager-5gf`): `library/backend/api_modular/user_state.py::get_new_books` and its `dismiss_new_books` companion (POST `/api/user/new-books/dismiss`) both returned bare `jsonify(...)` responses with no cache directives. `library/web-v2/js/marquee.js::initMarquee` does a single fetch on page load and never re-fetches; combined with browser heuristic caching of the no-Cache-Control JSON, after the prod chapter-artifact DB cleanup on 2026-05-03 the marquee continued to show phantom `.ch0NN.zh-Hans` titles in the user's open tab until they hard-refreshed. Both endpoints now set `Cache-Control: no-store, must-revalidate` and `Pragma: no-cache` (HTTP/1.0 fallback) on every response — per-user mutable state should never be cached anywhere. New `TestNewBooksNoCache` class in `library/tests/test_user_state_api.py` asserts both headers present on both routes. Audit of the wider `user_state.py` route surface (8 other per-user mutable endpoints — `/api/user/history`, `/api/user/downloads`, `/api/user/library`, `hide`/`unhide`, etc.) deliberately deferred to a separate release — a shared `@no_cache_response` decorator across all per-user routes is structural enough to deserve its own scope

- **Top Listened admin widget over-counted by ~700× and split books across stale audiobook_ids** (`Audiobook-Manager-ptj`, follow-through to the data-side of `Audiobook-Manager-e62`): `library/backend/api_modular/admin_activity.py::get_activity_stats` ran `SELECT audiobook_id, MAX(title), COUNT(*) FROM user_listening_history GROUP BY audiobook_id ORDER BY cnt DESC LIMIT 10`. Two compounding bugs: (1) Each `user_listening_history` row is a ~5-second position-update slice (98.3% of prod's 10,106 rows are 5-60 sec long) — `COUNT(*)` of slices is not "listens", it's position-update events. Prod 2026-05-03 showed "A Dirty Job: 3,671 listens" — actually 3,671 slices ≈ ~5 hours of real listening over March 1-24. (2) Library re-imports issue new `audiobook_id` values for the same book, but listening history retains the old IDs — "A Dirty Job" had two IDs in history (`114107` with 3,671 slices Mar 1-24, `115970` with 1 slice Apr 8). The `GROUP BY audiobook_id` treated them as different books. Fixed per Bosco's chosen semantic (Option C — total hours): replaced the query with `SELECT MAX(audiobook_id), title, SUM(COALESCE(duration_listened_ms, 0)) AS total_ms FROM user_listening_history WHERE title IS NOT NULL AND title != '' GROUP BY title ORDER BY total_ms DESC LIMIT 10` (collapses stale IDs by title; `MAX(audiobook_id)` picks the newest canonical id for the link). The `total_listens` aggregate metric is renamed `total_hours_listened` (float, hours) using the same slice-summing logic. Same `MAX(audiobook_id), title, GROUP BY title` collapse applied to the parallel `top_downloaded` query (downloads keep `COUNT(*)` since each row is one discrete event, not a slice). Front-end (`library/web-v2/js/utilities.js::loadActivityStats`): new `formatHours(ms)` helper renders milliseconds as `"Xh Ym"` / `"Xh"` / `"Xm"`; `renderTopList` refactored to accept a per-item formatter function. `library/web-v2/utilities.html` stat-card label changed from "Listens" to "Listening Time". 3 new regression tests in `library/tests/test_admin_activity_api.py::TestTopListenedSemantics` lock the slice-summing semantic, the stale-ID collapse, and the `total_hours_listened` float metric. No i18n parity needed — admin-only widget per `feedback_i18n_scope.md`. Source: Bosco screenshot 2026-05-03 — back-office Activity Audit dashboard showing implausible "3671 listens" for A Dirty Job

- **`scripts/bump-cachebust.sh` silently accepted `--help` (and any `-`-prefixed arg) as a literal cachebust stamp**, rewriting every `?v=…` reference in the 13 prod HTML files to `?v=--help` before being noticed. Root cause was the validation regex `^[a-zA-Z0-9._-]{1,32}$` — the `-` character is in the allowed set, so `--help` matched. Tightened to `^[a-zA-Z0-9._][a-zA-Z0-9._-]{0,31}$` (forbidding `-` as the first character) plus an explicit `--help`/`-h` short-circuit that prints usage and exits cleanly. Verified with 5 test cases: `--help` and `-h` show usage; `--foo` and `-bar` error and leave HTML files untouched; valid epoch stamps still work. Caught during the v8.3.10 prod incident on 2026-05-02 (operator running `bump-cachebust.sh --help` after a hot-patch deploy)
- **Chinese playback got stuck looping the last sampler chapter on prod (the production hostname)**: when a streaming-translated book had a short tail of fully-translated leading chapters from the sampler (`All the Light We Cannot See`: 5 sampler-complete chapters of 193, with chapter 4 being a 3:05 prologue snippet), `library/web-v2/js/shell.js`'s `ended` handler walked `translatedEntries` correctly through chapters 0→1→2→3→4, then at chapter 4 (the last entry) fell through to `clearPosition(currentBook.id)` — declaring a 193-chapter book "complete" at chapter 4. With the audio element in end-of-media state, the listener's tap-play triggered the default `<audio>` replay behaviour: seek to 0 of the current `src` and replay the same chapter-4 sampler webm. Chapters 5+ exist in the underlying audio but the streaming MSE pipeline was never engaged for them because the path-selection logic in `playBook` (`useTranslatedAudio = (entries.length > 0)`) is decided once at book-open time and not re-evaluated per chapter. Prod-only because QA had every chapter fully pre-translated, so QA's `translatedEntries` covered the full book. Two-file JS-only fix: `shell.js`'s `ended` handler now hands off to `window.streamingTranslate.check(bookId, locale, lastEntry.chapter_index + 1)` when reaching the end of `translatedEntries` (instead of clearing position); `library/web-v2/js/streaming-translate.js::checkAndInitStreaming` accepts an optional `startChapter` parameter (defaults to 0 for the normal book-open flow) and threads it into the `chapter_index` field of the `/translate/stream` POST. The handoff also nulls `translatedEntries` / `translatedChapterIdx` so the legacy ended handler doesn't fight with the streaming pipeline's own end-of-stream signaling on the shared `<audio>` element. ESLint clean on the patched files; the v8.3.10 `test_streaming_preload_wiring.py` regression guard (6 structural assertions on `streaming-translate.js`) all pass

- **Conversion Progress card column labels truncated at right edge on mobile** (`Audiobook-Manager-xld`): `library/web-v2/css/utilities.css` `.conversion-stats` was a fixed `repeat(3, 1fr)` grid at all viewports, so on ≤480 px phones the rightmost cells of each row (`In Staging`, `Conversion Rate`) got squeezed below their label widths and clipped. Reflowed to `repeat(2, minmax(0, 1fr))` inside the existing `@media (max-width: 480px)` block — preserves all 6 metrics in a 2×3 grid, lets labels wrap (`white-space: normal; overflow-wrap: anywhere`), and tightens label/value sizing so density still reads at thumb distance

- **Conversion Progress showed "0% Calculating…" indefinitely when there were 0 source files** (`Audiobook-Manager-pgb`): `updateConversionProgressBar`, `getConversionRateText`, and `getETAText` in `library/web-v2/js/utilities.js` had no branch for the `source_count === 0` empty-library case — the percent calc divides by zero on the server side (clamped to 0), the rate tracker can never observe a delta, and the ETA fell through to the catch-all `"Calculating..."` string. Now the progress bar fills to 100 %, the percent shows `—`, the rate shows `—`, and the ETA reads `"No sources to convert"`. The container also gets the `conversion-complete` class so the bar styling matches a fully-converted library

- **`Index file not found: …` placeholder text in Find Duplicates was clipped on narrow viewports** (`Audiobook-Manager-889`): the long absolute path returned by the API (e.g. `/var/lib/audiobooks/checksums/library.idx`) overflowed `.duplicates-list .placeholder-text` horizontally on phones because the placeholder rule did not opt into wrapping. Added an inside-the-existing `@media (max-width: 480px)` rule in `utilities.css` that switches `.duplicates-list .placeholder-text` to `overflow-wrap: anywhere; word-break: break-word; text-align: left` so paths wrap inside the card

- **Service Status card said "3/3 RUNNING" while listing only a subset of audiobook services** (`Audiobook-Manager-b7p`): `library/backend/api_modular/utilities_system.py::get_services_status` enumerated only the 3-entry `SERVICES` allowlist (the *control* allowlist used by start/stop/restart endpoints), so the status badge ignored `audiobook-api`, `audiobook-proxy`, `audiobook-redirect`, `audiobook-stream-translate`, `audiobook-scheduler`, `audiobook-shutdown-saver`, both `audiobook-translation-monitor-*.timer` units, `audiobook-enrichment.timer`, and the `audiobook-upgrade-helper.path/.service` pair. Added a separate read-only `STATUS_SERVICES` roster (15 units total — covers `audiobook.target` + every `audiobook-*` `.service`/`.timer`/`.path` shipped under `systemd/`); `get_services_status` now reports the full roster while `_service_control` continues to gate write operations on the original `SERVICES` allowlist. Each entry carries a new `controllable` boolean, and `library/web-v2/js/utilities.js::loadServicesStatus` honours it — units excluded from the control allowlist render with a read-only `—` glyph instead of start/stop/restart buttons (so the UI doesn't expose actions that would 400 on the backend). `_get_service_status_entry` also now treats `waiting` (path units) as "active" and accepts `static`/`alias` from `is-enabled` so `.target` and `.path` units don't falsely report as inactive/disabled. Two new regression tests in `TestGetServicesStatus` lock in the full unit roster and the controllable-vs-readonly split

## [8.3.10] - 2026-04-28

### Added

- **Defensive auto-clear of stale `upgrade-status` lock when the helper crashes mid-upgrade** (`Audiobook-Manager-ic4`): if `audiobook-upgrade-helper.service` exits abnormally during an upgrade, `/var/lib/audiobooks/.control/upgrade-status` was left with `running:true` indefinitely, blocking every subsequent `/api/utilities/check-upgrade` call with HTTP 400 "An operation is already in progress" — the upgrade UI lock from this morning's prod incident (21-hour-old lock from a v8.3.8.13 crash blocked the v8.3.9 upgrade until manually truncated). Mirrors the structural pattern of `library/translation_monitor/probe.py::reset_stuck_live_claims`: same problem class (worker crashes mid-operation leaving a `running:true` flag), same fix shape (timeout + liveness gate, then idempotent reset). New `_clear_stale_lock_if_safe` and `_helper_service_active` helpers in `library/backend/api_modular/utilities_system.py` use a two-condition gate before clearing — status-file mtime older than `UPGRADE_HELPER_STALE_TIMEOUT_SEC` (default 1800s = 30 min, ≈3× safety margin over a normal 5–10 min upgrade) AND `systemctl is-active audiobook-upgrade-helper.service` returns inactive/failed. Fails closed: `systemctl` query timeouts/missing-binary treat the helper as active so a real lock is never falsely cleared. Auto-clear emits a `logger.warning` line so operators can see when it fired. Wired into `_check_not_running` so every API call that gates on the lock benefits — no separate timer required. 12 new tests in `library/tests/test_utilities_system.py::TestStaleLockAutoClear` and `::TestHelperServiceActive` cover all branches (stale + inactive → cleared, fresh + running → not cleared, stale + active → not cleared, not-running → no-op, end-to-end via `_check_not_running`, plus systemctl probe state classification including timeout/missing-binary fail-closed)

### Changed

- **Pinned Debian apt versions in `Dockerfile` for reproducible image builds** (`Audiobook-Manager-rdd`): six previously-unpinned packages now carry exact Trixie version strings — `ffmpeg=7:7.1.3-0+deb13u1`, `mediainfo=25.04-1`, `jq=1.7.1-6+deb13u1`, `curl=8.14.1-2+deb13u2`, `libsqlcipher-dev=4.6.1-2`, `openssl=3.5.5-1~deb13u2`. Captured 2026-04-27 from `apt-cache policy` inside the same `python:3.14-slim` base image used by `FROM` so the pins are guaranteed available at the same APT priority. Verified via `docker run --rm <base> apt-get install …` against the pinned versions — all six resolve and install cleanly. Removed the `# hadolint ignore=DL3008` directive on the `apt-get install` line (DL3008 is "Pin versions in apt get install" — now satisfied). Revisit the pins on the next Debian release (Trixie point release or jump to Forky); bumping any pin ALSO requires re-validating the CVE notes at the top of `Dockerfile`, since some pins (notably ffmpeg) track unpatched-upstream CVEs that the Trixie security team will eventually backfill

- **CI now runs ESLint against `library/web-v2/js/`** (`Audiobook-Manager-qnn`): wires the v8.3.9 flat config (`library/web-v2/eslint.config.js`) into the `ESLint (web-v2)` job in `.github/workflows/ci.yml`. The job runs `npm ci` from `library/web-v2/` and `npx eslint` against `js/` — fails the build on any error. Pre-existing warnings (113 of them, mostly `no-unused-vars` for catch-block error parameters) remain as informational; new errors block. Adds `library/web-v2/package.json` + `package-lock.json` for the lint toolchain (`@eslint/js@^10.0.1`, `eslint@^10.2.1`); `node_modules/` is already gitignored. The eslint config now declares `sourceType: "script"` (matches the classic `<script>` tag loading pattern, fixed 378 false-positive no-undef errors), exhaustive browser globals, project-internal cross-file globals (`api`, `library`, `formatLocal`, `formatRelativeTime`, etc.), and `no-redeclare: { builtinGlobals: false }` so the file that declares each cross-file export doesn't trip the rule. Real bugs found and fixed in the same pass:
  - **`library/web-v2/js/library.js::_trySessionRecover`** — `return true` followed by `await SessionPersistence.clear(); return false` left the cleanup unreachable. Stale tokens accumulated in localStorage after every failed restore. Cleanup moved into the `catch` block where it actually runs
  - **`library/web-v2/js/library.js`** — duplicate `escapeHtml(text)` class member at line ~2468 silently overrode the canonical implementation (which uses `text == null` to preserve `"0"` and falsy-but-meaningful inputs); the duplicate's `if (!text)` form would have mis-handled `text === 0` if such input ever reached it. Duplicate removed
  - **`library/web-v2/js/library.js::createPaginationHTML`** — `let pages = []` was immediately overwritten in every branch; changed to `let pages` so the throwaway initializer doesn't lurk
  - **`library/web-v2/js/account.js::openAccountModal`** — the wrapper at the bottom of the file (`var _origOpenModal = openAccountModal; openAccountModal = function () { _origOpenModal(); loadPreferencesIntoModal(); };`) was DEAD CODE: `addEventListener("click", openAccountModal)` at line ~328 had already captured the original function reference, so the wrapper never fired and saved browsing preferences were never auto-loaded. The `loadPreferencesIntoModal()` call moved inline into the original function (after the auth check, where `authenticated` is implicit); dead wrapper deleted
  - **`library/web-v2/js/version-poller.js::shouldPromptFor`** — the dismiss-backoff branch referenced `dismissedFor` / `dismissedAt` / `BACKOFF_AFTER_DISMISS_MS` that were never declared in the module, so `dismissedFor === newVersion` always compared against `undefined` and the early-return never fired. The whole branch was vestigial — the file's docstring explicitly says (2026-04-25 decision) "every acknowledgement reloads," removing the stay-on-old-version escape hatch. Branch deleted to match the design
  - **`library/web-v2/js/utils.js`** — added the missing `formatRelativeTime(d)` function (locale-aware "X minutes ago" / "Y hours ago" via `Intl.RelativeTimeFormat` with absolute-time fallback). It was called from `utilities.js:2927` but never defined, throwing `ReferenceError` whenever a recent activity row needed to render its relative timestamp

- **`vm-test-manifest.json` opts in to `assert_enabled_timers_active` regression guard** (`Audiobook-Manager-cf2`): pairs with the `enable --now` fix in `Audiobook-Manager-hp2`. After `install_on_pristine_vm` in `/test` Phase 10b runs the project's install command on the VM, it now queries systemctl for every `/etc/systemd/system/audiobook-*.timer` and asserts each enabled timer is also `active` — catching the "enable without `--now`" upgrade-bug class going forward. Shutdown-only units (`WantedBy=halt.target reboot.target shutdown.target` *only*) are auto-exempted by the phase logic (those are designed to activate at shutdown, not at boot, so 'enabled but inactive' is the correct steady state for them). Skill change lives in `claude-test-skill` repo (`skills/test-phases/phase-10b-vm-lifecycle.md`); this project just declares the opt-in via the new `vm_testing.install.assert_enabled_timers_active.unit_pattern` field

### Fixed

- **`upgrade.sh`: api start-limit-hit race during the new `enable --now` phase eliminated by reordering** (`Audiobook-Manager-0q0`): when the v8.3.10 hp2 fix changed `enable_new_services` to use `enable --now` instead of bare `enable`, services started eagerly DURING the upgrade rather than waiting for the late `start_services` phase. This exposed a pre-existing race: `verify_installation_permissions` (which `chown -R audiobooks` and `chmod 755` on the entire install tree) ran AFTER `enable_new_services` in `do_upgrade`, so eager service starts saw a transient permission state (root-owned files left over from `apply_config_migrations`) and `audiobook-api` failed CHDIR into `/opt/audiobooks/library/backend` until it hit `StartLimitBurst` and stayed in failed state for ~1 minute. Discovered on QA's v8.3.9 → v8.3.10 native upgrade — smoke probe correctly reported "API health unreachable" and the operator had to `reset-failed && start` manually. Two-part fix: (1) moved `verify_installation_permissions` to run BEFORE `enable_new_services` so perms are correct at the moment `enable --now` triggers each start; (2) added a defensive `reset-failed`-and-retry-once loop inside `_enable_unit_smart` (mirrored in both `upgrade.sh` and `install.sh`) so any future transient issue self-recovers without operator intervention. Verified by re-running the upgrade against QA — clean start, no CHDIR errors, no StartLimit hits

- **Chinese auto-advance at chapter end on iPhone (and any iOS Chrome/Safari device)** (`Audiobook-Manager-dwa`): when a streaming-translated chapter ended, playback stopped and the listener had to manually tap play to resume. Root cause was iOS's user-gesture-chain enforcement: the post-`ended` chain in `library/web-v2/js/streaming-translate.js::advanceChapter` (POST `/translate/stream` → bitmap fetch → MSE rebuild → `sourceopen` → `audio.play`) crossed too many async ticks for iOS to consider the new playback as continuation of the user's original Play tap. The play() rejection was silently swallowed by `.catch(function () {})`. English (cached) auto-advance worked because `shell.js`'s ended handler does a single synchronous `src` swap. Fix: a new `maybePreloadNextChapter()` runs on every `timeupdate` event and, when fewer than `PRELOAD_TRIGGER_SEC` (10s) remain in the current chapter, eagerly POSTs `/translate/stream` for chapter+1 in the background. The response is stashed in `preloadedNextChapter`. At chapter end, `advanceChapter` checks for the preloaded bitmap and takes a fast path — straight to `enterBuffering` without any network round-trip — so `audio.play()` runs in the same task as the `ended` event and iOS allows the continuation. Slow path (preload missed because chapter shorter than the trigger, or fetch failed) falls through to the original POST flow with no regression. Cleanup paths (`enterIdle`, post-consume in `advanceChapter`) detach the timeupdate listener and clear `preloadedNextChapter` so a book-switch never splices cross-session data into the new playback

- **Subtitle side-panel: brighter active-cue highlight + faster scroll resync** (`Audiobook-Manager-ic5`): the active transcript line was hard to find at a glance. Previous `.transcript-cue.active` styling (`library/web-v2/css/i18n.css:403, 568`) used `background: rgba(197, 165, 90, 0.15)` — only 15% gold tint over the Art Deco dark wood — which combined with `parchment` (`#eddcc4`) text colour read as faintly-shaded rather than visibly playing. Bumped to 35% gold fill, brighter foreground (`#fff5d8` ≈ off-white), and a 12px box-shadow gold glow so the line is unmistakable on iPhone in bright light. Same change applied to the bilingual-panel variant for consistency. Separately, the side-panel auto-scroll was falling 4 full seconds behind narration after any user nudge — `USER_SCROLL_PAUSE_MS` reduced from 4000 ms to 1500 ms, and `scrollIntoView` switched from `behavior: "smooth"` to `behavior: "auto"` (smooth-scroll animation was sluggish enough on iPhone that the panel was perpetually trailing the narration; auto snaps in <16 ms and stays in lockstep)

- **`audiobook-shutdown-saver.service` now actually saves tmpfs staging on shutdown** (`Audiobook-Manager-c8l`): the unit declared `User=root` but its `ExecStart=/usr/local/bin/audiobook-save-staging` calls `require_audiobooks_user()` which exits 1 unless the invoking UID matches the `audiobooks` user. Result: every shutdown attempt FAILED with `error: audiobook-save-staging must run as the audiobooks user` and tmpfs files were never persisted to the library — verified via journalctl during v8.3.9 prod upgrade verification, which surfaced the same `Failed to start audiobook-shutdown-saver` from the upgrade-helper's restart loop. Fix: switch to `User=audiobooks Group=audiobooks` so newly-moved files inherit correct `audiobooks:audiobooks` ownership and the script's user-gate passes. The `systemctl stop audiobook-converter/mover` calls in the script (`scripts/audiobook-save-staging:69-71`) now silently no-op when invoked without privilege — acceptable because the shutdown sequence stops those services shortly afterwards anyway. Regression guard: `library/tests/test_shutdown_saver_user.py` (3 tests) asserts `User=audiobooks`, `Group=audiobooks`, and the canonical `ExecStart` path so the unit can't drift back

- **`upgrade.sh` and `install.sh`: newly-added timers/services now start in the current boot, not just at next reboot** (`Audiobook-Manager-hp2`): both scripts called `systemctl enable` without `--now`, so units added in a release sat `enabled` but `inactive (dead)` until the system was rebooted. Discovered after the v8.3.8.14 → v8.3.9 prod upgrade left both `audiobook-translation-monitor-live.timer` and `audiobook-translation-monitor-sampler.timer` enabled-but-dead — `systemctl list-timers` returned 0 matches even though the timers were correctly wired into `audiobook.target`. Fix: introduces `_enable_unit_smart()` (inline-duplicated in `upgrade.sh::enable_new_services` and `install.sh::do_system_install` because both bootstrap before any shared shell library is reachable on the target) which parses `[Install] WantedBy=` and uses `systemctl enable --now` for runtime units (audiobook.target, multi-user.target, timers.target dependents) but keeps plain `systemctl enable` for shutdown-only units (`WantedBy=halt.target reboot.target shutdown.target`) so `audiobook-shutdown-saver.service` is not erroneously activated during normal operation. The user-mode install path also gets `enable --now` (no shutdown-only units in that set, so blanket `--now` is safe). `uninstall.sh` was reviewed and left unchanged — its dynamic-discovery + `stop`-then-`disable` pattern (`uninstall.sh:285-345`) handles new units correctly without modification

## [8.3.9] - 2026-04-27

### Added

- **`INSTANCE_BADGE` env var plumbed through `docker-compose.yml`**: the pulsing instance-identifier pill in `library/web-v2/shell.html:22-37` (populated by `if (d.instance_badge)` at `shell.html:426`) has been available to native installs since v7.x via `INSTANCE_BADGE=...` in `/etc/audiobooks/audiobooks.conf`, echoed back through `/api/system/version` by `library/backend/api_modular/utilities_system.py:671`. This release adds `environment: INSTANCE_BADGE=${INSTANCE_BADGE:-}` to the Docker template so the same identifier can be passed to a containerized instance without editing the compose file. The variable is optional — leaving it unset renders no pill, which is the default behaviour for single-instance installations
- **Two-tier translation monitor**: automatically resets translation jobs that are stuck in claimed/running states beyond their expected duration so the queue keeps progressing instead of stalling on a worker that crashed or lost connectivity. Introduces `audiobook-translation-monitor-live.timer` (every 30s, scope `streaming_segments WHERE origin='live'`) and `audiobook-translation-monitor-sampler.timer` (every 5min, scope `sampler_jobs` + `streaming_segments WHERE origin IN ('sampler','backlog')`). Each tier runs idempotent SQL primitives in `library/translation_monitor/probe.py`:
  - **Stuck claim reset** — `state IN ('processing','claimed') AND started_at` past tier-specific timeout (60s live, 2h sampler) → clear `worker_id`, `started_at`, set `state='pending'` so the next worker poll picks the row up
  - **Retry budget sweep** — `retry_count >= 3 AND state NOT IN ('failed','completed')` → mark `state='failed'` with `error='retry budget exhausted (monitor)'`. Second-line defence for the case where the worker crashed mid-handler before its own retry-cap branch could fire
  - **Stuck `sampler_jobs` reset** — `status='running' AND updated_at >2h ago` → reset to `pending` (preserves `segments_done`); the next sampler sweep continues where the previous worker left off
  - **Live age alert** (informational) — live segments past `LIVE_AGE_ALERT_SEC` (default 120s) still pending/processing/claimed → emit `live_age_alert` event without mutating state. Distinct from claim reset: that catches *worker-stuck* claims at 60s; this catches *queue-depth* problems at 2 min where a healthy worker is just busy with prior work. Each segment alerts at most once per `cooldown_sec` (default 1h) to prevent log spam
  - **Capacity warning** — pending live segments > `LIVE_PENDING_PRESSURE_THRESHOLD` (default 50) AND at least one worker active → emit one `capacity_warning` event. Two-condition gate prevents false-fires when the system is fully idle (a large pending count with no active workers is a different failure mode that future work will address). Idempotent over `CAPACITY_WARNING_COOLDOWN_SEC` (default 5min)
- **`translation_monitor_events` audit-trail table** (migration `library/backend/migrations/025_translation_monitor_events.sql` + data-migration `data-migrations/009_translation_monitor_events.sh`): every action either monitor takes writes one row with `monitor`, `event_type`, `audiobook_id`, `segment_id`, `sampler_job_id`, `worker_id`, and a JSON `details` blob. Without an audit trail a reset is silent and indistinguishable from "the worker finished on its own" — which makes diagnosing a misbehaving worker impossible. Per-worker reset frequency is now answerable from one SQL query
- **Operator documentation**: new `docs/TRANSLATION-MONITOR.md` covers the architecture, the event-type taxonomy, threshold tuning (constants in `probe.py`), three diagnostic SQL queries (recent events / per-worker reset counts / retry-exhausted in last 24h), and commands for inspecting / forcing / disabling each tier. Cross-linked from `docs/ARCHITECTURE.md` "Streaming Translation Pipeline" section
- **Test suite**: `library/tests/test_translation_monitor.py` — 46 tests covering stuck-claim reset (live + sampler), `sampler_jobs` reset, retry-cap sweep, live-age alert (fires/skips/idempotent), capacity warning (threshold/no-workers/cooldown/details), idempotency (running a monitor twice yields zero events on the second pass), audit-trail correctness, event-type taxonomy enforcement, and structural wiring guards (units exist, manifest lists them, target Wants= the timers, release-requirements lists the new table, data-migration 009 declares the right `MIN_VERSION`)
- **Wiring**: `audiobook.target` Wants= both new timers; `install.sh` enables them in its system-mode timer-enable loop; `upgrade.sh::enable_new_services` adds them to its `standalone_units` array (idempotent); `scripts/install-manifest.sh` lists all four new units in `CANONICAL_UNITS` and both new scripts in `CANONICAL_WORKERS`; `scripts/release-requirements.sh` adds `translation_monitor_events` to `REQUIRED_DB_TABLES` and bumps `RELEASE_REQUIREMENTS_VERSION` to `8.3.9`. Stub `probe_gpu_instance_health()` returns a structurally-correct payload so call sites are stable when a real GPU/inference-backend health probe lands in a future release

### Fixed

- **VM map pristine path drift**: the `/test` VM map referenced the retired `<test-vm-name>.pristine-2026-04-03.qcow2` in two places; corrected to the current `pristine-2026-04-17.qcow2` so `/test` Phase V can actually find the backup it restores from
- **Stale v8.3.8 release-staging tree removed**: gitignored but still on disk at `build/audiobook-manager-8.3.8/` (13 MB) plus `build/audiobook-manager-8.3.8.tar.gz` and its `.sha256` — orphans from the previous release that never got cleaned up; `build/` removed entirely
- **Pylint annotations on translation_monitor**: narrowed the bare `except Exception` in `library/translation_monitor/db.py::resolve_db_path` to `except (ImportError, AttributeError)` so the config-import fallback no longer swallows real bugs; added `# pylint: disable=too-many-arguments` with a one-line rationale to `library/translation_monitor/events.py::log_event` (the 8 named columns are the audit-trail signature, not a refactoring opportunity); added file-level `# pylint: disable=invalid-name,broad-exception-caught` plus `main()` docstrings to `scripts/translation-monitor-live.py` and `scripts/translation-monitor-sampler.py` (hyphenated module names are intentional; the broad-except is the documented "don't crash the timer" pattern)
- **Bandit B608 false-positive suppression**: `library/tests/test_translation_monitor.py:93,120` and `library/translation_monitor/probe.py:262` carry static-SQL-with-`?`-placeholders patterns that trip B608's regex; suppressed with explicit `# nosec B608 - …` rationale on the line where bandit registers the AST node (the f-string fragment, not the surrounding `conn.execute(`). Required hoisting the SQL into a named `sql_insert_seg` / `sql_insert_job` variable in the tests so the nosec lands on bandit's exact registration line — `conn.execute( # nosec` does not work because bandit anchors the node mid-call. `scripts/sampler-reconcile.py:255` gained a `# nosemgrep: dangerous-os-exec-tainted-env-args` next to its existing `# nosec B606`
- **Cryptography pin bumped to 47.0.0**: `library/requirements.txt` and `library/requirements-docker.txt` raised from `cryptography>=46.0.7` to `>=47.0.0`. The cascade required bumping `pyopenssl>=26.1.0` (26.0.0 carried `cryptography<47`); `pip check` confirms the dependency tree is consistent
- **Markdownlint config updated**: `.markdownlint.json` `MD013` was set to an 800-char line-length that triggered 20+ errors on existing CHANGELOG bullets (the new release entries routinely cross 1000 chars by design); switched to `MD013: false` and added `MD041: false` so a badge-first README doesn't trip first-line-heading. `MD024`/`MD033`/`MD036`/`MD060` disables preserved
- **ESLint flat config seeded for `library/web-v2/js/`**: new `library/web-v2/eslint.config.js` (ES-modules, `@eslint/js` recommended, browser globals, `no-unused-vars: warn`, `no-console: off`). Wiring into a runnable lint pass is filed as a follow-up bd issue — npx-launched ESLint 10 walks parent-ward into a malformed package.json which needs its own remediation
- **Translation-monitor sys.path bootstrap (Phase 10a P0 release blocker)**: `scripts/translation-monitor-live.py` and `scripts/translation-monitor-sampler.py` were inserting `_HERE.parent` (e.g. `/opt/audiobooks`) into `sys.path` instead of `_HERE.parent / "library"` where the package actually lives. Result: every systemd timer fire crashed silently with `ModuleNotFoundError: No module named 'translation_monitor'`, leaving the entire two-tier monitor non-operational on a fresh v8.3.9 install. The fix swaps the candidate iteration order so the package directory (`<root>/library`) is checked first, and inserts that exact path. The unit-test pair (`test_live_script_imports_cleanly` / `test_sampler_script_imports_cleanly`) didn't catch this because in-process `importlib.spec_from_file_location` inherits the test runner's `sys.path` — added `test_live_script_runs_in_clean_env` and `test_sampler_script_runs_in_clean_env` as subprocess-based regression guards that exec the scripts with `PYTHONPATH` stripped, mirroring `systemd ExecStart=`
- **Backfill `chapter_translations_audio` for orphan `chapter.webm` files**: a window in earlier 8.3.x releases produced consolidated `chapter.webm` files at `<streaming_audio_root>/<book>/ch<NNN>/<locale>/chapter.webm` without inserting the corresponding `chapter_translations_audio` row. The `GET /api/audiobooks/<book>/translated-audio?locale=xx` endpoint then omitted those chapters, so the front-end legacy player loaded the FIRST present chapter index — which on books missing ch=0 meant skipping the intro entirely and starting at ch=1 from `position=0`, matching the symptoms of the prod incident on 2026-04-27. New data migration `data-migrations/010_backfill_chapter_translations_audio.sh` (`MIN_VERSION="8.3.9"`) walks the streaming-audio tree and `INSERT OR IGNORE`s a row for every `chapter.webm` whose `(book_id, chapter_index, locale)` tuple is missing, with `ffprobe`-derived `duration_seconds`. Idempotent — repeated runs are no-ops

## [8.3.8.14] - 2026-04-27

### Fixed

- **UFW preset diverged between Dev and QA, silently breaking the dev Docker-stack hostname**: 2026-04-26 cloudflared on the local host was returning 404 for the dev Docker-stack hostname even though the tunnel ingress was correctly configured (after API update) and the Dev VM's Caddy was listening on 8085. Root cause: Dev's UFW had ports 22, 5001, 8443, 8090, 8080, 8084 open but **not 8085**, while QA's UFW had 8085 from a manual fix. Cloudflared's outbound TCP from the host to `<dev-vm-ip>:8085` was silently dropped by Dev's firewall. `install.sh` and `upgrade.sh` now reconcile UFW rules for the canonical port set (`5001/tcp 8090/tcp 8080/tcp 8443/tcp 8084/tcp 8085/tcp`) on every install AND every upgrade — `ufw allow` is idempotent, and the `upgrade.sh` block uses `ufw status | awk` to skip already-allowed ports so existing installs catch up cleanly without log spam. Gated on `command -v ufw` and `ufw status | grep -q active` so non-UFW hosts (or UFW-inactive hosts) are skipped silently. Block lives right after the Caddy reverse-proxy install in `install.sh:1853` and right after the Caddy reload in `upgrade.sh` (in the systemd-reload neighborhood)
- **In-app upgrade UI showed "Restoring services after upgrade failure..." despite the upgrade actually succeeding** — `upgrade.sh`'s post-upgrade smoke probe (line 2928 release-tarball branch, line 3278 from-project branch) ran unconditionally as long as `DRY_RUN != true`, but `scripts/upgrade-helper-process` invokes `upgrade.sh --skip-service-lifecycle --yes` and the helper's own service-stop happens BEFORE upgrade.sh runs and service-start happens AFTER upgrade.sh exits. The smoke probe therefore ran while services were still stopped, found `audiobook-redirect.service: inactive (ExecMainStatus=15)`, `audiobook-mover.service: inactive (ExecMainStatus=15)`, `audiobook-api: not running`, and `API health endpoint unreachable at http://127.0.0.1:5001/api/system/health` — declared "4 FAILURE(S), 2 warning(s)", and exited with code 1. The helper saw exit-1, branched into its failure-recovery path at `scripts/upgrade-helper-process:516`, wrote the status `"Restoring services after upgrade failure..."`, then proceeded to start services (Step 7) and the actual deployment was already correct (VERSION = 8.3.8.13, all services started cleanly). The user saw a misleading "failure" UI on a successful upgrade. Reproduced on prod 2026-04-26 during the v8.3.8.13 in-app upgrade. Fix: gate both smoke-probe blocks in `upgrade.sh` on `SKIP_SERVICE_LIFECYCLE != "true"` in addition to the existing `DRY_RUN != "true"` gate. The helper does its own post-start verification (Step 8: poll `/api/system/health` for up to 30s); the redundant pre-service-start probe in upgrade.sh was always wrong for the in-app flow and the gate was the missing piece. CLI `./upgrade.sh` invocations (without `--skip-service-lifecycle`) continue to run the smoke probe as before — that path manages services itself, so the probe runs after `start_services`. Comment blocks on both upgrade.sh smoke-probe sites updated to document the helper-driven service lifecycle and why the gate exists

## [8.3.8.13] - 2026-04-26

### Fixed

- **iOS Chrome portrait player-clipping survived v8.3.8.8/v8.3.8.9 because `theme-art-deco.css` was forcing body to `min-height: 100vh`** (`Audiobook-Manager-g9f`): A listener's iPhone 17 Pro Chrome iOS still showed the bottom row of player controls (`1x`/`倍速`/`CC`/transcript/lang/`×`) clipped behind Chrome's persistent bottom action bar even after v8.3.8.9 capped `<html>` at `min(100svh, var(--app-height, 100svh))`. Live diagnostic on a listener's actual device — added via `?debug=viewport` instrumentation in `library/web-v2/js/shell.js::setupViewportDebugOverlay` (gated behind the query param, invisible to all other users) — produced ground truth: `100svh = 676`, `100lvh = 788`, `documentElement.cH = 676` (correct cap), but `body.getBoundingClientRect().height = 788` (broken). Chrome iOS reports `100svh` and `visualViewport.height` correctly; the cap on `<html>` was working. The body was 112 px taller than `<html>` because `theme-art-deco.css:186` declared `body { min-height: 100vh }` — and `theme-art-deco.css` loads after `shell.css`, so its `min-height: 100vh` (= 788 px on iOS Chrome portrait) won the cascade and forced the body box to the layout viewport. Per CSS spec `min-height` overrides `max-height` when they conflict, so v8.3.8.9's body cap was a no-op there. Same root cause produced the landscape-collections-won't-scroll bug: in landscape the iframe's bottom-of-body region was sized to the layout viewport too, leaving content unreachable. Fix: `library/web-v2/css/shell.css` body rule changed to `html body` selector (specificity 0,0,2) with explicit `min-height: 0` to override the theme's 0,0,1 rule; `height` and `max-height` both clamped to `min(100svh, var(--app-height, 100svh))` as belt-and-suspenders. Belt-and-suspenders defense added on the mobile player too: `max-height: min(50svh, calc(var(--app-height, 100svh) * 0.5))` plus `overflow-y: auto; -webkit-overflow-scrolling: touch` so even if a future browser update breaks the body cap again, the player can never extend past half the visible viewport. Verified end-to-end on a listener's actual iPhone 17 Pro Chrome iOS portrait (body rect = 676, content-frame = 628 top=47 bot=676, all four player rows visible above Chrome's action bar) AND landscape (body rect = 338, collections scroll restored). The viewport diagnostic overlay (`setupViewportDebugOverlay`) ships permanently as a maintenance tool because Apple does not allow remote DevTools inspection of Chrome iOS — when the next iOS-Chrome viewport regression appears, hitting `?debug=viewport` on any environment immediately surfaces `100vh`/`100svh`/`100dvh`/`100lvh`, `visualViewport.*`, `--app-height`, `safe-area-inset-*`, and rendered rects of `<body>`/`#shell-header`/`#content-frame`/`#shell-player`. Documentation: new "Viewport Diagnostic Overlay" section added to `docs/CSS-CUSTOMIZATION.md`. Audit-driven side fixes that landed in the same release window (separate commits): 4 `_fake_run` mock signatures in `library/tests/test_tts_factory.py` updated to accept `**kwargs` after v8.3.8.10 added `encoding="utf-8", errors="replace"` to `subprocess.run()` in `edge_tts_provider.py` (CI red since the v8.3.8.10 push); `ffmpeg` added to `.github/workflows/ci.yml` apt install (was missing, causing `test_streaming_tts_consolidation.py` to fail in CI environments only); 5 `scripts/*.py` (`batch-translate`, `email-report`, `verify-translations`, `embed-cover-art`, `sampler-reconcile`) wired into `scripts/install-manifest.sh` with documented exception comments per the project's "new-script wiring enforcement" rule; `scripts/stream-translate-worker.py` added to `upgrade.sh` (was in install.sh but missing from upgrade.sh)

## [8.3.8.12] - 2026-04-25

### Added

- **Version-update banner — `library/web-v2/js/version-poller.js`**: addresses the gap that bit a listener's iPhone Chrome on 2026-04-25, where the tab stayed open with cached HTML referencing the old `?v=` cachebust stamps and continued running the broken pre-v8.3.8.9 CSS for hours after the prod hot-patch was live. The shell now polls `/api/system/version` every 60 s (only while the document is visible — `Page Visibility API` defers polling on backgrounded tabs to spare battery and API load), and when it detects a version different from the one captured at page load, renders an Art Deco banner pinned just above the player. The banner has two buttons: a `Reload` action and a close (`×`) — **both** trigger `location.reload()`. There is intentionally no "stay on the old version" escape hatch: once a deploy is detected, any acknowledgement (action button or close) refreshes (per explicit user decision 2026-04-25). The reload uses a plain `location.reload()` — NO cookie wipe, NO storage wipe, NO `Clear-Site-Data` header. The HTML's `Cache-Control: no-cache` and the `?v=` cachebust rotation handle invalidation surgically; auth cookies and accessibility preferences in localStorage are intentionally preserved. i18n via existing `t()` infrastructure: `update.available` / `update.reload` / `update.dismiss` keys added to `library/locales/en.json` and `library/locales/zh-Hans.json`; banner re-renders on `localeChanged` event so a mid-session locale switch updates the banner text live (zh-Hans listeners use it; this MUST work). Pre-existing cachebust automation (`scripts/bump-cachebust.sh` rewrites `?v=` stamps on every deploy) handles the actual cache invalidation; this banner closes the loop for already-open tabs. Regression-guarded by `test_version_poller_wired_into_shell` and `test_update_i18n_keys_present_in_both_locales` in `library/tests/test_shell_css.py`

## [8.3.8.11] - 2026-04-25

### Fixed

- **Whisper non-speech markers (`¶`, `♪`, lone punctuation) crashed edge-tts and bypassed the silent-segment fallback**: 3 sampler segments held in `state='failed'` on prod after v8.3.8.10 because their VTT bodies were `¶¶ ¶¶` or just `.` — Whisper's convention for instrumental music or sound effects that produce no real speech. `_vtt_to_plain` returned the markers as plain text (5 chars in the worst case), `_synthesize_segment_audio`'s `if not text.strip()` check happily passed them along to edge-tts, which crashed because the input wasn't synthesizable Mandarin. Fix: in `_synthesize_segment_audio`, after `_vtt_to_plain`, strip whitespace + Unicode punctuation (`unicodedata.category().startswith("P")`) + the explicit non-speech markers `¶♪♫♩♬`. If nothing remains, return `None` and fall through to the silent-segment fallback added in v8.3.8.10. Catches the legitimate "Whisper transcribed music" case at the same boundary as the legitimate "empty VTT" case

## [8.3.8.10] - 2026-04-25

### Fixed

- **`subprocess.run(..., text=True)` crashed on non-UTF-8 stderr from ffmpeg/ffprobe/edge-tts**: 91 sampler segments accumulated in `state='failed'` with `UnicodeDecodeError: 'utf-8' codec can't decode bytes ... invalid continuation byte`. Root cause: source-file metadata (chapter titles, ID3 tags) authored in legacy single-byte encodings was being echoed by ffmpeg/ffprobe to stderr; Python's strict UTF-8 decode (the default for `text=True`) raised before the worker could even inspect the exit code — the segment opus had been written successfully, but the decode crash caused the bounded retry handler to flip the row to `state='failed'` after 3 attempts. Fix: replace `text=True` with `encoding="utf-8", errors="replace"` at all `subprocess.run` sites that capture output: `scripts/stream-translate-worker.py::split_audio_segment` (line 310), `_get_chapter_audio_and_timing`'s ffprobe fallback (line 605), `library/localization/chapters.py::_chapters_from_ffprobe` and `extract_chapter`, and `library/localization/tts/edge_tts_provider.py::synthesize`. Decode replacement keeps stderr legible for the error message without crashing on bytes that don't matter
- **Music / silence segments stalled MSE playback by leaving holes in the audio chain**: 47 segments (8 with VTT cues but no spoken text + 39 with `ValueError: No speech detected` from Whisper) accumulated on prod with either `state='completed', audio_path=NULL` or `state='failed'`. The frontend's MSE chain has no path that handles a "completed" segment with missing audio — it stalls indefinitely waiting for bytes that will never arrive. Fix: when `_synthesize_segment_audio` returns `None` (its documented contract for empty translated VTT), generate a silent WebM-Opus matching the source segment's duration via `_synthesize_silent_segment_audio` (new helper). Container/codec/sample-rate match the spoken-segment helper exactly so Task 10 chapter consolidation can `ffmpeg -c copy` across mixed spoken/silent segments without re-encoding. Subtitle cues remain accurate (their timestamps are unaffected). Also: `process_segment` now catches `ValueError("No speech detected ...")` from `generate_subtitles` and falls through with empty VTT, letting the silent-segment fallback complete the segment with `audio_path` set instead of bouncing through the retry handler. Regression-guarded by `test_synthesize_silent_segment_audio_creates_valid_webm` and `test_process_segment_no_speech_falls_back_to_silent_segment` in `library/tests/test_streaming_tts_consolidation.py`

## [8.3.8.9] - 2026-04-25

### Fixed

- **`stream-translate-worker.py` silently swallowed TTS exceptions, leaving "completed" rows with NULL audio_path** (`Audiobook-Manager-g9f`): the inner TTS try/except at lines 420-442 caught `Exception` from `_synthesize_segment_audio`, logged `WARNING`, and reported `audio_path=None` to the coordinator. The coordinator wrote `state='completed', audio_path=NULL` — the MSE chain on the frontend reads `state='completed'` as "done", tries to fetch the per-segment audio, hits 404, and stalls indefinitely. 20 orphan rows accumulated in 24h of prod operation (1 live priority p=0 blocking Pronto playback for the listener on 2026-04-25, 18 sampler rows scattered across multiple books — exact pattern of "translation never happened, waited 30+ minutes"). The "VTT alone is still useful, so a TTS failure downgrades to text-only" rationalization in the prior comment was the silent-fallback anti-pattern from the v8.3.8.6 sampler-burst venv RCA — the VTT-only fallback was never actually reachable by the player, the MSE chain has no path that handles a missing-audio "completed" segment. Fix: let TTS exceptions propagate to the outer retry handler at line 485, which already has bounded retry (cap=3), error column persistence, and the v8.3.8.6 idempotent re-run that skips STT+translation when `vtt_content` is already populated — turning a transient edge-tts blip into a sub-second retry instead of a permanent broken segment. The legitimate `_synthesize_segment_audio` → None case (empty VTT — music/silence segments per the function docstring) is preserved unchanged. `library/tests/test_streaming_tts_consolidation.py::test_process_segment_tts_failure_does_not_silently_complete` flips the prior `test_process_segment_tts_failure_degrades_to_text_only` test (which had been *enforcing* the bug) to assert the opposite invariant: TTS exception → `result is False`, segment-complete callback never invoked, retry_count incremented, error column populated, worker_id/started_at cleared for re-claim
- **iOS Chrome mobile player still clipped after v8.3.8.8** (`Audiobook-Manager-g9f`): A listener's iPhone 17 Pro Chrome continued to show only the player's cover + title row, with all four wrapped control rows hidden behind Chrome's persistent bottom nav, even after v8.3.8.8 bumped `--player-height` 100 → 200 px. Root cause: the player wasn't being clipped by its own `min-height` — the entire `<body>` was extending behind the toolbar. `library/web-v2/css/shell.css` sized `<html>` to `var(--app-height, 100dvh)`, where `--app-height` is set by `setupViewportFix()` from `window.visualViewport.height`. On iOS Chrome `visualViewport.height` matches the layout viewport (i.e. INCLUDES the area behind the persistent bottom nav), and `100dvh` aliases to `100lvh` on the same engine — so `<html>` was always taller than the visible area. The body's flex column placed the player at the bottom edge of `<html>`, which sat behind Chrome's nav. v8.3.8.8's height bump made the bug *more visible* (200 px of clipped player vs 100 px) but did not address the source. Fix: cap `<html>` height at `min(100svh, var(--app-height, 100svh))`. `100svh` is the small viewport (with all UI showing) and on iOS Chrome correctly excludes the persistent bottom nav; the `min()` lets `--app-height` win when smaller (on-screen keyboard shrinks the visual viewport) and caps it when larger (the iOS Chrome bug case). Comment block on `html` and the mobile `@media` block updated to document why `100svh` is mandatory and why `100dvh` is forbidden. `shell.js::setupViewportFix` comment header expanded to record that on iOS Chrome the computed `bottomChrome` evaluates to `0` and iframe consumers should not depend on it
- **Regression guard for `<html>` height cap**: `library/tests/test_shell_css.py::test_html_height_capped_at_100svh` asserts the exact `min(100svh, var(--app-height, 100svh))` formulation is present and that `var(--app-height, 100dvh)` does not return. Belt-and-braces against future "simplification" replacing `svh` with `dvh`, since `dvh` was the original setting that hid this bug from desktop dev

## [8.3.8.8] - 2026-04-24

### Fixed

- **Mobile player controls hidden behind iOS Chrome bottom nav bar**: A listener's iPhone (Chrome iOS) showed the player's cover + title row but ALL controls — play/pause, -30/+30, scrubber, speed, CC, close — were clipped. Audio + subtitles worked, but the listener had no way to pause, seek, or close the player. Root cause: on narrow-mobile (`@media max-width: 768px`) the player flex-wraps its 5 child bars into 4 rows totaling ~184 px of content, but `min-height: calc(100px + safe-area-inset-bottom)` only reserved ~134 px. `body { overflow: hidden }` clipped the overflow; iOS Chrome's bottom nav bar (which, unlike iOS Safari, does NOT collapse on scroll) occluded whatever escaped. The v8.3.6 "mobile player bottom clipping" fix with `--player-height: 100px` worked on Safari because Safari's bottom chrome DOES retract — iOS Chrome exposes the gap. Fix: bump `--player-height` to 200 px at the mobile breakpoint so `min-height` reserves enough vertical space for all four wrapped rows (row 1: cover + info ~56 px · row 2: controls ~44 px · row 3: extras ~44 px · row 4: progress ~40 px = 184 px + internal padding). `height: auto` still lets the bar shrink on breakpoints that need less. Affects `library/web-v2/css/shell.css` only — no JS or HTML changes

## [8.3.8.7] - 2026-04-24

### Fixed

- **`streaming-translate.js` did not auto-advance chapters on MSE end-of-stream**: the streaming player loaded the active chapter's segments into MediaSource, played them, and then sat silent at `audio.currentTime == audio.duration` with no next-chapter transition. Affected books whose ch=0 is a short Audible frame ("This is Audible." clip of 1-3 segments) — e.g. 115401, 115852, 116062 — which played their ~1-3 second intro and stopped, even though the actual content in ch=1 was fully cached. Root cause: `shell.js`'s `audio.addEventListener('ended', …)` only advances chapters for the LEGACY cached-chapter path (`translatedEntries`) and explicitly comments that "the streaming MSE path is unaffected: streamingTranslate owns its own end-of-stream signaling" — but `streaming-translate.js` had no `ended` listener of its own. Fix: installs a chapter-advance listener inside `enterStreaming()` that, on `audio.ended` while `state === STREAMING`, tears down the current `MseAudioChain`, removes the listener, POSTs `/api/translate/stream` with the incremented `chapter_index`, and re-enters buffering so the replay loop can feed the new chapter's segments. Listener is also removed in `enterIdle()` and on book-switch so dead-session callbacks can't fire. `totalChapters` is captured from the `/translate/stream` response (see backend fix below) so the advance handler knows when to stop at end-of-book
- **`/api/translate/stream` buffering response was missing `total_chapters`**: the `_fully_cached_response` branch already returned it, but the `buffering` branch did not, meaning the chapter-advance client could not tell when it had reached the last chapter without a separate book-metadata fetch. Now both branches return `total_chapters`. Covered by `test_buffering_response_includes_total_chapters` in `test_streaming_translate.py`
- Regression-guarded by `test_streaming_translate_js_has_chapter_advance_on_ended` in `test_streaming_retry_and_claim.py` — a static source scan that asserts the `advanceChapter` function exists, an `ended` listener is installed and removed, the POST body references `nextChapter`, and `totalChapters` is tracked
- **`_fully_cached_response` was missing `segment_bitmap`**: chapter-advance POST to `/api/translate/stream` for a fully-cached chapter returned `{state: "cached"}` without a bitmap, so the frontend's `enterBuffering` received `undefined` and no-oped its populate-and-transition block — the player sat in BUFFERING after a successful advance call. Now both the cached and buffering response branches return `segment_bitmap` built from `_get_segment_bitmap`. Covered by `test_cached_response_includes_segment_bitmap` in `test_streaming_translate.py`
- **`get_book_translated_audio` sampler-incomplete filter overreached on stuck `sampler_jobs.status`**: v8.3.8.6 added a filter that hides sampler-origin audio when `sampler_jobs.status != 'complete'` to prevent dead-ends from partial samples. But `sampler_jobs.status` drifts — orphan-repair and ad-hoc `UPDATE streaming_segments` flows deliver all audio without touching the sampler_jobs row, leaving books with status='running' forever even though every segment has `audio_path` and every consolidated `chapter.webm` exists on disk. The filter then hid fully-playable audio (book 115852 returned `[]` from `/translated-audio` despite 269/269 segments complete + both chapter.webm files valid, 325 KB and 40 MB). Authoritative signal is the actual segment state: sampler is incomplete iff `COUNT(*) FROM streaming_segments WHERE state != 'completed' OR audio_path IS NULL > 0` for that (book, locale). Falls back to `sampler_jobs.status` only when streaming_segments has zero rows. Also includes a one-off data repair: `UPDATE sampler_jobs SET status='complete' WHERE status='running' AND no streaming_segments rows are pending or audio-less` — 14 rows repaired on prod
- **`streaming-translate.js::MseAudioChain` never signalled end-of-stream**: the chain appended segments but never called `mediaSource.endOfStream()`, so the `<audio>` element reached its last buffered timestamp and sat there with `readyState=2, ended=false`, paused silently. That prevented the chapter-advance `ended` handler from firing. Added `markEndOfStream()` + in-flight-append watchdog to `_drain()` — when the caller signals no more segments will be enqueued AND the queue is empty AND no fetches are in flight, the MediaSource transitions to `'ended'` and the `<audio>` element fires `ended`. Called from `enterStreaming` when `chapterIsFullyKnown(currentChapter)` and from `onSegmentReady` when the final segment for a chapter arrives. Per-chapter segment totals are tracked in `chapterTotals[ch]` (populated from `bitmap.total` in `enterBuffering`)

## [8.3.8.6] - 2026-04-24

### Fixed

- **`sampler-burst.sh` spawned workers with system `python3` (no `edge_tts`)**: line 68 hardcoded `${AUDIOBOOKS_HOME}/venv/bin/python` — wrong by `library/`. The canonical venv is `${AUDIOBOOKS_HOME}/library/venv/bin/python` (set by `audiobook-config.sh` as `AUDIOBOOKS_VENV`). The broken-path `[[ -x ]]` check then silently fell back to system `/usr/bin/python3`, which has no `edge_tts` module — every TTS synthesis call failed with `No module named edge_tts`. Net effect on prod: 4 of every 5 segments completed with VTT only, no `audio_path`, no `.webm` on disk. The user clicked play and heard 30 s of audio (the one segment from the systemd worker) followed by silence. Now uses `AUDIOBOOKS_VENV` like `stream-translate-daemon.sh` does, and **hard-fails** if the venv python isn't executable or can't `import edge_tts` — silent fallback class of bug closed
- **`_ensure_chapter_segments` skipped chapters with existing sampler rows**: pre-fix the function early-returned when ANY row existed for `(book, chapter, locale)`, so when the sampler had pre-enqueued a partial range at p=2 and the user pressed play, no live p=0 rows were created and live playback dead-ended. Now promotes pending sampler rows to `origin='live'` (sidesteps the `origin='sampler' AND priority<2` trigger), drops their priority, then back-fills any missing segment indices with fresh `live` rows
- **`_get_segment_bitmap` falsely declared chapters "fully streamed" from a partial sampler**: `streaming_done` was `len(completed) == total` — trivially true when the sampler had enqueued + completed only a few segments. The phantom "complete" status caused `chapter_translations_audio` to be written for a 30 s sample, which the frontend treats as "full chapter available" and dead-ends after the sample. Now compares against `_chapter_segment_count(_get_chapter_duration_sec(...))` with a 1-segment slack for rounding — the chapter is "done" only when the full expected segment count is present
- **`/api/audiobooks/<id>/translated-audio` exposed partial sampler rows as full translations**: the endpoint returned every `chapter_translations_audio` row regardless of completeness. A book with a 13-segment sampler that finished 1 segment got served the consolidated 30-second `chapter.webm` as "chapter 0 fully translated" — the player loaded it, played 30 s, and stopped. Now hides rows whose `audio_path` is under `${AUDIOBOOKS_STREAMING_AUDIO_DIR}/` when `sampler_jobs.status != 'complete'` for that locale. Legacy batch-translation rows under the library tree are always returned (they were produced by the v7 per-chapter pipeline and are fully playable)
- **`segmentBitmap[ch] = "all"` sentinel broke subsequent `.add()` calls**: `onChapterReady` set the bitmap entry to the string `"all"` to mark a chapter fully cached. If a later p=0 segment_ready arrived for that chapter (e.g. a freshly-activated chapter after the sampler-only chapter was promoted), the next call did `segmentBitmap[ch].add(seg)` → `TypeError: "all".add is not a function`. The bitmap now resets the `"all"` sentinel back to a fresh `Set` on incoming segments — a chapter is manifestly NOT fully cached if the worker is still emitting new segments for it
- **`stream-translate-worker.py` always used `STREAMING` workload hint**: the worker hardcoded `WorkloadHint.STREAMING` for every segment, routing sampler/backlog work to the warm pool and burning warm-instance cost on bulk pretranslation that has no latency budget. Now reads `segment["origin"]` — `'live'` keeps STREAMING, `'sampler'` / `'backlog'` route to LONG_FORM (Vast.ai scale-to-zero + RunPod backlog), giving dual-farm throughput for bulk work
- **`whisper-server` Docker image missing GHCR package linkage**: added `LABEL org.opencontainers.image.source` so the image registry page links back to `TheBoscoClub/Audiobook-Manager` (matches the convention used by other org Docker images)
- **`stream-translate-worker.py::process_segment` was not idempotent**: the worker unconditionally ran STT + translation on every claimed row, even when `vtt_content` / `source_vtt_content` were already populated from an earlier partial run. Before this change, an operator-driven "reset orphan row to `state='pending'`" incurred another RunPod Whisper GPU hit plus DeepL per-char cost to regenerate the SAME translated text. It also meant there was no recovery primitive for rows with a valid VTT but a missing/bad `audio_path` — e.g. the 400 legacy `.opus` rows (books 115401, 115852) left behind by the pre-v8.3.3 synth path and the 6,687 `audio_path IS NULL` rows left behind by the sampler-burst venv bug above. Now: if `segment['vtt_content']` is non-empty, the worker skips `split_audio_segment` / STT / `generate_subtitles` entirely and feeds the pre-existing VTT directly to `_synthesize_segment_audio`. `output_dir` is gated on the STT branch (`Path | None`) so the cleanup block only runs when a tempdir was actually created. Covered by 3 new tests in `library/tests/test_streaming_tts_consolidation.py` pinning (1) no STT calls when VTT present, (2) works with only `vtt_content` (legacy `.opus` rows have no `source_vtt_content`), (3) full STT still runs for empty/whitespace/None VTT
- **`streaming-translate.js::enterBuffering` MSE-starvation on short chapters**: books whose ch=0 had fewer than `BUFFER_THRESHOLD (6)` segments stalled forever at "正在准备…… N / M" with `audio.currentTime=0, readyState=0`. Root cause: the `bitmap.all_cached` fast-path early-returned via `enterStreaming()` BEFORE `segmentBitmap[chapterIndex]` was populated from `bitmap.completed`. Inside `enterStreaming`, the replay loop iterated an empty `Set`, never called `mseChain.enqueueSegment()`, and the MSE source buffer stayed empty indefinitely. Observed during v8.3.8.6 orphan-repair browser proof on books 115401 (1-seg ch=0 Audible intro), 115852 (3-seg ch=0), 116062 (1-seg ch=0). Fix: populate `segmentBitmap[chapterIndex]` from `bitmap.completed` BEFORE the `all_cached` short-circuit. Regression test `test_streaming_translate_js_populates_bitmap_before_all_cached_shortcut` in `test_streaming_retry_and_claim.py` enforces the ordering via static source scan
- **`claim_next_segment` session-state filter overreached to sampler/backlog rows**: the `sess.state NOT IN ('stopped','cancelled','error')` guard was designed to prevent live-playback rows from being silently resumed after a user presses Stop (Bug E from v8.3.2). But the filter applied to ALL `streaming_segments` rows regardless of `origin`, which meant a single user Stop on a book froze all pretranslation work (sampler-burst, backlog fill) for that (book, locale) pair. This exact pattern blocked the v8.3.8.6 orphan repair for books 115401, 115852, and 116062 until the operator manually transitioned their `streaming_sessions.state='stopped'` rows back to `'buffering'`. Fix: added `s.origin != 'live'` carve-out to the claim SQL so the session-state block applies ONLY to live rows. Sampler and backlog rows are controlled by `sampler_jobs.status` and worker liveness, not the user's playback session. 3 new tests in `test_streaming_retry_and_claim.py`: (1) sampler + backlog rows claimable under stopped session, (2) live rows STILL blocked under stopped session (regression guard on the original Bug E invariant), (3) priority ordering honored when live-blocked rows coexist with sampler-eligible rows in the same queue

### Documentation

- **`docs/RCA-v8.3.8.6-chinese-audio-silence.md`**: comprehensive RCA covering the catastrophic QA-to-prod regression. Executive summary, timeline of QA-green → prod-red, primary technical failure (sampler-burst venv silent fallback), six concurrent pre-existing failures uncovered during fix (including 400 legacy `.opus` orphan rows, MSE buffer-threshold stalls on short-chapter books, claim-queue session-blocking interactions), layer-by-layer breakdown of why seven independent layers of defense all missed it (unit tests, dev VM, QA VM where AI + human both reported green, `/test` phases, pre-release smoke probe, post-deploy observability), root-trait analysis of the silent-fallback anti-pattern, repair log for the 7,089 orphan rows recovered via idempotent TTS regen at zero paid-API cost, eight concrete recommendations with owners + timelines to ensure DEV and QA actually work as intended going forward

## [8.3.8.5] - 2026-04-24

### Changed

- **`sampler-burst` default is now DETACH (interactive-friendly)**: previous behavior blocked the terminal on a drain-polling loop — so the operator couldn't close their terminal without `Ctrl+Z` / `bg` / `disown` gymnastics, and a `Ctrl+C` would fire the `EXIT` trap and SIGTERM the workers they'd just spawned. New default: after spawning, the script prints a monitoring hint (`sqlite3`, `pgrep`, `tail -f`) and returns exit 0 immediately. The workers are backgrounded children; non-interactive bash doesn't `huponexit`, so they keep running after the shell detaches. The `EXIT`/`INT`/`TERM` traps that kill children are now gated on `--wait` — they only install when the caller explicitly asks to stay attached

### Added

- **`--wait` flag** for cron/CI callers that want the old drain-polling behavior plus a non-zero exit code on `--timeout` (exit 3). The traps that SIGTERM workers on script exit only install under `--wait`. Paired with `--timeout DUR`, `--wait` gives scripted callers the same deterministic semantics as v8.3.8.4

## [8.3.8.4] - 2026-04-24

### Added

- **`sampler-burst --workers N` / `--add-workers N` semantics**: the previous version only stacked new workers on top of whatever was already running. Now:
  - **`--workers N`** (default, **REPLACE** semantics): any existing burst workers are gracefully `SIGTERM`ed so they finish their current segment (~30–60s on cold GPU, 90s grace window), then N fresh workers spawn. Gives predictable pool-size control without orphaning workers
  - **`--add-workers N`** (**ADD** semantics): existing burst workers keep running; N new workers stack on top. For when you want to ramp throughput incrementally
  - **Cap enforcement**: total `stream-translate-worker.py` count across the host is capped at `MAX_WORKERS_TOTAL=16` including the systemd on-demand worker. Requested counts that would push past the cap are clamped to the remaining slot budget with a user-visible `note:` line showing what was skipped and why. Mutually exclusive; the two flags can't both be given
  - **Existing-worker discovery** filters the systemd unit's `MainPID` out of the `pgrep -f stream-translate-worker.py` set. Works whether the prior burst parent is alive, exited, or re-parented to init via `nohup`
  - Regression suite in `library/tests/test_sampler_burst_modes.py` (16 tests) pins every invariant: arg-parsing mutex, default=replace, cap math, TERM-before-KILL, grace=90s, systemd exclusion from burst count
- **Test bypass for the user-gate helpers**: `AUDIOBOOKS_SKIP_USER_GATE=1` env var makes both shell (`lib/audiobook-config.sh`) and Python (`library/config.py`, inline copies in `email-report.py` / `embed-cover-art.py`) helpers no-op. `library/tests/conftest.py` sets it before any script module is imported, so all 4729 tests see a no-op gate regardless of the CI runner's uid. Production scripts never set this

## [8.3.8.3] - 2026-04-23

### Added

- **Shared `require_audiobooks_user()` helper**: new function in both `lib/audiobook-config.sh` (shell) and `library/config.py` (Python). Every script that reads/writes the audiobook DB, reads the operator config at `/etc/audiobooks/audiobooks.conf`, or spawns worker subprocesses now fails fast with a clear `sudo -u audiobooks <script>` diagnostic when invoked as any other account. The DB and config are `0640 audiobooks:audiobooks` by design; running as root or an interactive user bypasses the permission model the systemd units rely on. Applied to 13 scripts: `sampler-burst.sh`, `stream-translate-daemon.sh`, `audiobook-status`, `audiobook-purge-cache`, `audiobook-save-staging`, `audiobook-save-staging-auto`, `audiobook-translations`, `sampler-reconcile.py`, `stream-translate-worker.py`, `batch-translate.py`, `verify-translations.py`, `embed-cover-art.py`, `email-report.py` (last two use an inline copy of the helper — no `library/` `sys.path` setup in those)

### Fixed

- **`sampler-burst.sh` silent-drain bug**: `_pending_count()` used `sqlite3 ... || echo 0` — so a transient DB-query failure (e.g. running as a user without group membership) was interpreted as "queue drained" and the main loop exited immediately with `Queue drained after 0s` even with thousands of pending rows. Now returns `999999` on query failure so the loop keeps polling until its wall-clock timeout fires; the new user-gate catches the common case (wrong user) before spawning workers anyway
- **`sampler-burst.sh` worker log path collision**: `/tmp/sampler-burst-N.log` was flat and unscoped, so a second user (or second invocation) hit `Permission denied` trying to overwrite files owned by whoever ran first. Now writes to `/tmp/sampler-burst-$$/worker-N.log` — per-invocation directory, no collisions
- **Missing `/usr/local/lib/audiobooks` symlink on existing deployments**: `install.sh` creates `/usr/local/lib/audiobooks → ${target}/lib` on fresh installs, but three existing deployments were discovered without it (probably wiped by a historical partial uninstall). Without the symlink, any script that sources `audiobook-config.sh` from the canonical `/usr/local/lib` path fails with "file not found" on startup. Added defensive create in `upgrade.sh::audit_and_cleanup` so subsequent upgrades self-repair

## [8.3.8.2] - 2026-04-23

### Fixed

- **`sampler-burst.sh` spawned workers with no provider credentials**: the script sourced `/usr/local/lib/audiobooks/audiobook-config.sh` (canonical DEFAULTS) but never sourced `/etc/audiobooks/audiobooks.conf` (operator OVERRIDES + STT/DeepL keys). Workers inherited a bare-defaults environment — on any deployment with a library path override (e.g. `AUDIOBOOKS_LIBRARY=/mnt/media/Audiobooks/Library`), every segment failed at file resolution; without `AUDIOBOOKS_RUNPOD_*` / `AUDIOBOOKS_DEEPL_API_KEY` exported, workers raised `RuntimeError("No STT provider configured")` on every dispatch. Now mirrors the systemd pattern (`Environment=` then `EnvironmentFile=`): sources defaults first, then wraps `audiobooks.conf` in `set -a` / `set +a` so every assignment is exported to worker subprocesses. Honors `$AUDIOBOOKS_CONFIG` override
- **`stream-translate-daemon.sh` same latent defect**: even though it only runs under systemd today, anyone invoking it manually (debug, cron, future wrappers) would hit the same missing-env issue. Added the same defensive `set -a` / source `audiobooks.conf` / `set +a` block. Idempotent under systemd where `EnvironmentFile=` already populated those vars
- **Missing CLI symlinks for sampler admin tools**: `sampler-burst` was only accessible by full `/opt/audiobooks/scripts/sampler-burst.sh` path despite being a documented user-facing admin command; `sampler-reconcile` (referenced by `docs/SAMPLER.md` and `MULTI-LANGUAGE-SETUP.md`) had no short-name at all. Both now registered in `SCRIPT_ALIASES` (install.sh + upgrade.sh — duplicated but kept in sync) so `refresh_bin_symlinks` auto-creates `/usr/local/bin/sampler-burst` and `/usr/local/bin/sampler-reconcile` on every install/upgrade
- **Broken-symlink sweep missed `sampler-*`**: `upgrade.sh::audit_and_cleanup` glob was `audiobook*` only, so if a future release removed a sampler-* CLI, the stale symlink would linger. Extended to `\( -name "audiobook*" -o -name "sampler-*" \)`
- **CodeQL `py/log-injection` defense in `sampler.py::enqueue_sampler`**: callers already validate `locale` at the boundary (sampler_hook iterates env-whitelisted locales; admin API rejects non-canonical slugs), but the log line used raw `str(locale)` / `str(scope)`. Added private `_safe_log()` helper (mirrors `_safe_log_value` in `streaming_translate.py`) that strips CR/LF/null/control chars and truncates to 200. CodeQL alert #522 dismissed as false-positive with the caller-validation + explicit-sanitizer reasoning documented on the alert

## [8.3.8.1] - 2026-04-23

### Fixed

- **Release tarball missing critical directories**: `create-release.sh` used an explicit allowlist that had drifted from the project layout. The v8.3.8 GitHub tarball shipped at 1.2M instead of 2.4M — missing `data-migrations/`, `config-migrations/`, `caddy/`, `Dockerfile` + `docker-compose.yml` + `docker-entrypoint.sh`, `docs/`, `ACKNOWLEDGEMENTS.md`, and `bootstrap-install.sh`. Impact: any `--from-github` install or upgrade silently skipped every data migration (including 008 which ships the `sampler_jobs` table and `streaming_segments.origin` column), silently skipped config migrations, and omitted the Docker deployment artifacts. Allowlist expanded to cover all runtime-required directories plus `ACKNOWLEDGEMENTS.md` and user-facing `docs/`. Library + docs rsyncs now exclude Claude session artifacts (`.claude*`, `*.jsonl`) so nothing internal leaks in
- **Release-requirements gate didn't catch whole-table features**: `scripts/release-requirements.sh` only declared required DB columns — migrations that add a whole new table (like `sampler_jobs` in 8.3.8) slipped past. Added `REQUIRED_DB_TABLES` array plus matching `missing_tables` report path; `scripts/smoke_probe.sh` extended to probe required tables. Both use `declare -p` guard so older envs running pre-8.3.8.1 release-requirements.sh stay backward-compatible

## [8.3.8] - 2026-04-23

### Added

- **6-minute pretranslation sampler**: every book gets its opening 6 minutes pretranslated per enabled non-EN locale at scan time. Library-wide discovery for non-EN listeners (preview any book in their locale without GPU wait) and runway for the live pipeline when a user commits. Scope algorithm in `library/localization/sampler.py::compute_sampler_range`: ≥ 6 min, extend to chapter boundary if within `SAMPLER_MAX_EXTEND_SECONDS` (3 min) slack, otherwise hard-stop at 6 min. See `docs/SAMPLER.md`
- **Sampler priority invariant enforced at the DB layer**: new `streaming_segments.origin` column (`live` | `sampler` | `backlog`) plus `BEFORE INSERT/UPDATE` triggers that `RAISE(ABORT)` when `origin='sampler' AND priority < 2`. Makes it physically impossible for sampler work to starve live-playback cursor (p0) or buffer-ahead (p1) work
- **`sampler_jobs` table** tracking per-`(audiobook, locale)` status + progress; driven by `segment-complete` callback; drives the library-browse "🎧 6-min Sample" affordance
- **Scan-time sampler hook** `library/scanner/utils/sampler_hook.py` — fires on every new book insert for each enabled non-EN locale. Failures logged and swallowed; sampler is enrichment, never blocks ingestion
- **Locale-addition reconciler** `scripts/sampler-reconcile.py` — enqueues sampler jobs for every `(book, locale)` pair missing a `sampler_jobs` row; idempotent; `--dry-run`, `--locale`, `--max-books` flags
- **Sampler API endpoints** in `api_modular/streaming_translate.py`:
  - `POST /api/translate/sampler/prefetch` — admin-triggered enqueue
  - `GET /api/translate/sampler/status/<id>/<locale>` — single-book status + chapter audio URLs when complete
  - `GET /api/translate/sampler/batch-status?ids=&locale=` — bulk-query up to 100 books at once; used by library browse
  - `POST /api/translate/sampler/activate` — called by frontend when user crosses the adaptive buffer-fill threshold; creates p0/p1 segments from cursor forward
  - `GET /api/translate/warmth` — returns aggregate STT-provider warmth across every configured backend (RunPod, Vast.ai, self-hosted whisper-gpu) plus adaptive `buffer_fill_threshold` and a per-provider `providers: [{name, ready, endpoint_id}, ...]` array for richer diagnostics
- **Adaptive buffer-fill threshold (provider-agnostic)** — segment 3 when NO configured STT provider has ready workers (4.5-min runway), segment 4 when at least one provider is warm (4-min runway). Warmth probe iterates every configured provider family (RunPod `api.runpod.ai`, Vast.ai `run.vast.ai`) and caches 60s. Default on probe failure / no provider configured: assume cold (safer)
- **Dual-farm STT round-robin** (`library/localization/pipeline.py::_select_from_candidates`) — when 2+ STT backends are configured, parallel workers rotate across farms instead of hammering whichever happens to be first in the candidate list. Modes tunable via `AUDIOBOOKS_STT_DISTRIBUTION`: `round_robin` (default, process-wide atomic counter), `random` (uniform), `primary` (pre-8.3.8 legacy — always picks `remote[0]`). Gives N× throughput on backfills when paired with `sampler-burst.sh`
- **`scripts/sampler-burst.sh`** — parallel worker fan-out for sampler backfills. Spawns N (default 4, max 16) `stream-translate-worker.py` processes, waits for `streaming_segments` queue to drain, gracefully TERM+KILL cleanup on SIGINT/EXIT. Refuses to run alongside active `audiobook-stream-translate.service` without `--force` (prevents N+1 worker competition). Integer-validated `--workers` and duration-parsed `--timeout` reject shell-injection inputs. Exit codes: 0 drained, 2 bad arg, 3 timeout. Also wired into `sampler-reconcile.py --burst N` for enqueue-then-drain in one command
- **"🎧 6-min Sample" book-card affordance** — `library.js::applySamplerAvailability` chunks rendered book IDs in batches of 100, queries `/api/translate/sampler/batch-status`, flips `.btn-sample` visibility on cards whose sampler is complete. Sapphire-bordered to distinguish from the full-play button. Curated zh-Hans translation for the label and tooltip
- **Release-requirements manifest** `scripts/release-requirements.sh` — declarative `REQUIRED_CONFIG_KEYS`, `REQUIRED_SYSTEMD_UNITS`, `REQUIRED_DB_COLUMNS`. Upgrade/install emit actionable remediation snippets for missing entries
- **Post-upgrade functional smoke probe** `scripts/smoke_probe.sh` — probes `systemctl is-active` (with expected-inactive whitelist for timer-triggered units), `/api/system/health` response, DB schema coverage, and **STT provider readiness for whichever backend(s) the operator configured** via the provider-agnostic `_probe_stt_providers` path (RunPod, Vast.ai, self-hosted GPU Whisper — multiple peers supported; no configured provider prints INFO instead of failing). Wired into BOTH `upgrade.sh` success paths AND `install.sh`; hard-fails the workflow when the system isn't actually functional post-upgrade
- **Schema migration 024** (`library/backend/migrations/024_streaming_origin_and_sampler.sql`) + matching data migration `data-migrations/008_streaming_origin_and_sampler.sh` — idempotent; verified on scratch SQLite
- **install.sh streaming config stubs are now provider-agnostic**: fresh `audiobooks.conf` lists commented stanzas for the translation backend (`AUDIOBOOKS_DEEPL_API_KEY` — DeepL is currently the only supported translator) alongside peer STT backend options the operator can pick ONE OR MORE of — RunPod serverless (`AUDIOBOOKS_RUNPOD_*`), Vast.ai serverless (`AUDIOBOOKS_VASTAI_SERVERLESS_*`), self-hosted GPU Whisper (`AUDIOBOOKS_WHISPER_GPU_HOST`/`_PORT`), and a note about CPU-only `faster-whisper` as an advanced option. Named providers are recipes, not requirements — see `docs/SERVERLESS-OPS.md`

### Service-account UID/GID is now auto-matched and configurable

Prior releases hardcoded `AUDIOBOOKS_CANONICAL_UID=935` and
`AUDIOBOOKS_CANONICAL_GID=934` in `install.sh` and the `Dockerfile`,
which fails on hosts where either slot is already claimed by an unrelated
account (e.g., hosts where GID 935 holds an `empower` or similar group).
v8.3.8 fixes both sides of this:

- **`install.sh` auto-probes for a free matched pair** (UID == GID),
  starting at `AUDIOBOOKS_PREFERRED_UID=935 AUDIOBOOKS_PREFERRED_GID=935`
  (both overridable via environment variables) and walking upward to the
  first matched number that is free on this host. Matched UID:GID
  simplifies Docker bind-mount portability and mirrors how mainstream
  container images assign service identifiers.

- **`upgrade.sh` detects UID != GID** on existing installs and
  interactively offers to realign via `scripts/migrate-audiobooks-uid.sh`.
  The prompt is skipped in `--yes` and `--dry-run` modes so unattended
  automation isn't blocked. Operators running attended upgrades just
  answer `y` and the script takes care of `usermod`/`groupmod` +
  chowning every audiobook-owned path under `/opt/audiobooks`,
  `/etc/audiobooks`, `/var/lib/audiobooks` (including the Docker
  `docker-data` bind-mount), and `/srv/audiobooks`.

- **`scripts/migrate-audiobooks-uid.sh`** now accepts `--uid N --gid N`
  explicitly, and auto-probes for a free matched pair when called with
  no args.

- **`Dockerfile`** accepts `AUDIOBOOKS_UID` and `AUDIOBOOKS_GID` as
  `ARG` build-args (both defaulting to a matched `935:935`). Operators
  who want the Docker image to match a non-default host UID can build
  with `docker build --build-arg AUDIOBOOKS_UID=1042 --build-arg AUDIOBOOKS_GID=1042 ...`
  and the in-container `audiobooks` user will match exactly. `install.sh`
  exports the resolved host values so this step is straightforward.

### Operator action required (one-time, only if upgrading pre-v8.3.8 with UID != GID)

If your host has an existing `audiobooks` account with mismatched UID/GID
(e.g. 951:949 from older installs) AND you want the new matched convention,
`upgrade.sh` will prompt interactively. Answer `y`; the script handles
everything.

To skip the prompt but match later manually:

```bash
sudo bash /opt/audiobooks/scripts/migrate-audiobooks-uid.sh            # auto-pick matched pair
sudo bash /opt/audiobooks/scripts/migrate-audiobooks-uid.sh --uid 1042 --gid 1042
sudo bash /opt/audiobooks/scripts/migrate-audiobooks-uid.sh --dry-run  # preview only
```

If you keep your existing mismatched UID/GID, everything continues to
work — the `Dockerfile` build-args let you align the container image to
match your host when you rebuild the Docker image.

- **Cachebust stamp automation** `scripts/bump-cachebust.sh` — one stamp per deploy, atomically rewrites every `?v=<stamp>` in `web-v2/*.html`. Wired into both `upgrade.sh` (after HTML sync, before service restart) and `install.sh`. Replaces the manual `?v=` bumping every JS/CSS change required — root cause of the recurring "user runs stale JS after a deploy" class of incident (v8.3.4 qalib 2000-ID URL-overflow 400 was one). Stamp validation rejects shell-injection inputs. 8 regression tests pin the rewrite contract + shellcheck cleanliness + upgrade/install wiring
- **Profile preference live-apply** — `account.js::saveBrowsingPref` now dispatches `audiobooks:preference-changed` CustomEvent after persisting each preference. `library.js::_wirePreferenceLiveApply` listens and routes by key: `view_mode` → CSS class toggle (instant), `sort_order`/`items_per_page`/`content_filter` → re-apply + reload audiobooks. No hard browser refresh required. (Deferred since the Localization-RND merge, finally un-gated.)
- **`docs/EMAIL-SETUP.md`** — end-to-end SMTP configuration guide covering Resend (recommended for single-domain deployments — cleanroom SES, no PGP wrap), Gmail (app-password requirement), Microsoft 365 / Outlook.com, Protonmail Bridge (with explicit callout of why it breaks Apple mail via `554 5.7.1 [CS01]`), generic MTA relay, mailx/s-nail smoke-test wrappers. STARTTLS vs implicit-SSL vs plaintext decision matrix. Common failure-mode table with diagnoses

### Fixed

- **upgrade.sh version-ordering bug (SEVERE — root cause of the v8.3.7.1 prod regression)**: `do_upgrade()` was writing the new `VERSION` file before `apply_data_migrations` ran, so the migration dispatcher's gate read the new version, saw `installed > MIN_VERSION`, and silently skipped every data migration. This is why v8.3.7.1 landed on prod with three missing columns (`streaming_segments.retry_count`, `streaming_segments.source_vtt_content`, `audiobooks.chapter_count`) despite the dispatcher being invoked — and why the streaming worker kept crashing with `sqlite3.OperationalError: no such column`. Fixed by capturing `_DO_UPGRADE_PRE_VERSION` at the top of `do_upgrade` before any file write, exporting for `apply_data_migrations`. Belt-and-suspenders: migration gate now treats empty/unknown `installed_version` as "must run"
- **upgrade.sh `audit_and_cleanup` orphan-systemd wipe (SEVERE)**: the orphan-unit check fell back to `${SCRIPT_DIR}/systemd` when `${target}/systemd` was missing. When upgrade.sh was copied to `/tmp/` for a `--from-github` bootstrap, `SCRIPT_DIR=/tmp` and `/tmp/systemd` didn't exist — every installed `audiobook-*.service` appeared "orphaned" and was `rm -f`'d. Fixed with three-tier source resolution (`$project/systemd` → `$target/systemd` → `$SCRIPT_DIR/systemd`), each candidate only accepted when it contains `audiobook*.service` files, safety gate that skips the destructive loop entirely when no trusted source exists
- **Install / upgrade now validate they produced a functional system** — both paths run `release-requirements.sh::validate_release_requirements` + `smoke_probe.sh` before printing success. A passing `rsync` + `systemctl enable` is no longer treated as proof of a functional release. Dry-run safely skips the gates
- **Ruff format drift eliminated across `library/` and `scripts/`** — 46 files reformatted to the project's canonical style. `except (A, B):` lines annotated with `# fmt: skip` to preserve explicit tuple-parens (the `test_no_py2_except_comma.py` regression guard bans unparenthesized multi-exception excepts; ruff 0.15.11 would otherwise collapse them)
- **Shfmt drift eliminated** on `install.sh`, `upgrade.sh`, `scripts/bump-cachebust.sh`, `scripts/migrate-audiobooks-uid.sh`, `scripts/release-requirements.sh`
- **Bandit B108 /tmp in tests**: `library/tests/test_batch_translate.py::test_required_flags` now uses `tmp_path` fixture instead of hardcoded `/tmp/x.db`. `library/tests/test_streaming_translate.py:757` annotated `# nosec B108` — the `/tmp/../etc/hosts` string is a security test input exercising the path-traversal rejection logic, never touches the filesystem
- **`scripts/bump-cachebust.sh` documented as an intentional wiring exception** per `upgrade-consistency.md` "New-Script Wiring Enforcement" — build-time helper shelled out by `install.sh` + `upgrade.sh`, not a service, not a user-facing CLI
- **Prod `audiobook-enrichment.service` hot-patched** on the local host — the installed unit at `/etc/systemd/system/audiobook-enrichment.service` still referenced the non-existent `${AUDIOBOOKS_HOME}/venv/bin/python` path; replaced with the v8.3.8 `${AUDIOBOOKS_HOME}/library/venv/bin/python` path, `daemon-reload`, `reset-failed`. Unit is now `inactive` (healthy steady state for timer-triggered service) instead of `failed`
- **`docs/EMAIL-SETUP.md` sample SMTP key is now an obvious placeholder** — the previous Resend-prefix sample was replaced with `YOUR_RESEND_API_KEY_HERE`. Eliminates any chance of grep-for-prefix collisions mistaking the docs for a real key
- **`caddy/maintenance.html:8` semgrep `missing-integrity` false positive suppressed** with an inline `<!-- nosemgrep: missing-integrity -->` comment. The flagged `<link rel="icon">` is an inline `data:image/svg+xml` URI — SRI is N/A for data URIs (no network fetch to validate)
- **`.vulture_whitelist.py` added** to the repo root — 555 entries generated by `vulture library/ --make-whitelist`. Near-universal false positives (Flask route handlers dispatched via `@bp.route`, pytest fixtures resolved by parameter name, dataclass fields consumed by serialization). Header documents regeneration procedure and whitelist-aware invocation

### Security

- **Bandit B608 suppression comments correctly anchored**: `scripts/scan_supplements.py`, `scripts/enrichment/__init__.py`, and `backend/api_modular/streaming_translate.py` previously placed `# nosec B608` on the `cursor.execute(...)` line, but bandit tracks B608 on the f-string construction line. Moved each f-string onto a single annotated assignment (`_sql_* = f"..."  # nosec B608 ...`) and added matching `# nosemgrep` suppression on the execute call. All three queries were already safe — placeholder interpolation is `?,?,?` only (int-validated values), column names are validated against a hardcoded allowlist (`_SCALAR_COLUMNS`), and locale is `_sanitize_locale`-validated
- **Semgrep SSRF warning on STT warmth probe suppressed**: `streaming_translate.py::_probe_stt_warmth` builds `https://{api.runpod.ai,run.vast.ai}/v2/{endpoint}/health` from a hardcoded scheme/host and admin-only env vars (`AUDIOBOOKS_RUNPOD_STREAMING_WHISPER_ENDPOINT`, `AUDIOBOOKS_VASTAI_SERVERLESS_STREAMING_ENDPOINT`); no user input reaches the URL, and every call is authenticated with a Bearer API key. Added `# nosemgrep: python.lang.security.audit.dynamic-urllib-use-detected.dynamic-urllib-use-detected` with an inline rationale comment
- **19 CodeQL alerts dismissed as false-positive after per-alert review** — 8 `py/path-injection` + 9 `py/log-injection` + 1 `py/reflective-xss` in `streaming_translate.py`, plus 1 `py/log-injection` in `docker/whisper-server/whisper_server.py`. Every flagged sink is already protected by the in-file sanitizers `_sanitize_locale` (regex `^[a-zA-Z]{2}(?:-[a-zA-Z0-9]{1,8})?$` — forbids traversal and HTML metacharacters), `_validate_audio_path` (absolute-path containment check under `_streaming_audio_root`), `_safe_join_under` (re-resolves and re-validates containment), and `_safe_log_value` (strips CRLF/NUL/control chars via `re.sub(r"[\r\n\x00-\x1f\x7f]", "_", ...)`). Each dismissal was written via the GitHub code-scanning API with a concrete rationale identifying the relevant sanitizer by name and line

### Changed

- **`streaming_segments.priority` schema comment** updated from `0=P0 cursor, 1=P1 chase, 2=back-fill` to `0=P0 cursor, 1=P1 chase, 2=sampler, 3=backlog`, reflecting the four-tier priority model
- **`segment-complete` callback** now captures segment `origin` before the state update. For `origin='sampler'` segments, increments `sampler_jobs.segments_done` and flips status to `'complete'` once `segments_done >= segments_target`

## [8.3.7.1] - 2026-04-22

### Fixed

- **`upgrade.sh` no longer prints "Upgrade complete!" after a mid-run sudo failure**: both `do_upgrade` call sites (local-project path at `upgrade.sh:2992` and GitHub-release path at `upgrade.sh:2704`) discarded the function's return code. Because `do_upgrade` runs `set +e` internally (its flow control relies on nonzero returns from helpers like `compare_versions`), a sudo-credential prompt in a non-interactive shell, rsync permission error, or out-of-disk condition would cause `do_upgrade` to `return 1` — which the caller ignored, continuing straight to `start_services` + `validate_auth_post_upgrade` + `echo "Upgrade complete!"`. VERSION on disk remained at the OLD version while the UI and admin saw success. Surfaced during v8.3.7 prod upgrade in this release cycle when `sudo -v` prompted for a password the non-interactive shell couldn't supply: `sudo: a terminal is required to read the password`, `Error: Sudo access required` — followed immediately by the script cheerfully restarting services and declaring "Upgrade complete!" with 8.3.1 still on disk. Now both call sites capture `upgrade_rc=$?`, emit a loud red `=== Upgrade FAILED ===` banner when nonzero, still restart services so the machine doesn't stay offline, and `exit "$upgrade_rc"` so callers (release automation, systemd invocations, operators reading the log) see the real outcome

## [8.3.7] - 2026-04-21

### Added

- **In-flight VTT stitched from `streaming_segments` (#68)**: `/api/audiobooks/<id>/subtitles` now merges cached `chapter_subtitles` rows with a `streaming_segments` index (deduped by `(chapter_index, locale)`), so a chapter whose VTT file has not yet been finalized on disk still appears in the manifest the moment the first completed segment lands — `subtitles.js` polling can discover live-streaming tracks without waiting for end-of-chapter consolidation. The companion route `/api/audiobooks/<id>/subtitle/<chapter>/<locale>` falls through to a stitched VTT built from `streaming_segments` when no cached file exists (or exists in DB but is missing on disk); stitching strips per-segment `WEBVTT` headers and emits a single `WEBVTT` + concatenated cues in `segment_index` order. For `locale='en'` the stitcher pulls `source_vtt_content` (Whisper transcript is locale-agnostic); other locales pull `vtt_content` where `streaming_segments.locale` matches. Stitched VTT is never cached on disk — always rebuilt from segment rows so late-arriving segments appear on next fetch. Error discrimination preserved: cached row with missing file still returns `VTT file missing on disk` (404); no row at all returns `Subtitle not found` (404)

### Changed

- **Inaccurate GPU cold-start copy replaced for edge-tts path (#54)**: `library/backend/translation/generate_translated_audio.py` and `user_request_translated_audio.py` were emitting `Waking up the GPU server. Cold starts can take a minute or two…` under `phase='gpu_spinup'` — copy carried over from the XTTS-on-Vast.ai era. Current TTS provider for zh-Hans is Microsoft `edge-tts` (API service, no GPU, no cold start), and the sub-second operation surfaced a minute+ wait to the listener that never happened. Both sites now emit `Starting voice synthesis…`. The phase string (`'gpu_spinup'`) is preserved — downstream subscribers key off the phase, not the message; renaming the phase is a follow-up
- **Comprehensive docs sync to v8.3.7 surface area**: `docs/ARCHITECTURE.md` (footer → 8.3.7, new subsections on in-flight VTT stitching, `_safe_join_under` / `_validate_audio_path` / log-injection helpers, deferred legacy-queue state, nested-arcname `transfer.py`, canonical UID=935/GID=934 in install flow, `streaming_segments.source_vtt_content` / `retry_count` columns); `docs/INSTALLER-ARCHITECTURE.md` (new "Canonical Service-Account UID/GID" section + `scripts/migrate-audiobooks-uid.sh` row in file-by-file map); `docs/STREAMING-TRANSLATION.md` + `docs/STREAMING-TRANSLATION.zh-Hans.md` (schema adds `source_vtt_content` / `audio_path` / `retry_count`, new "In-flight VTT Stitching" and "Deferred Legacy-Queue State" sections); `docs/MULTI-LANGUAGE-SETUP.md` + `docs/SERVERLESS-OPS.md` + `SECURITY.md` (version footers → 8.3.7 / 2026-04-22); `docs/TROUBLESHOOTING.md` (new section 13 covering Docker cold-boot UID mismatch, stale 字幕生成失败 toast, transcript scroll snap-back, missing in-flight track, `transfer.py` segment collisions); `library/web-v2/help.html` (new "Real-Time Streaming Translation" and "Mobile Transcript Layout" subsections, picked up by the existing `string_translations` overlay for zh-Hans)
- **CI pytest job now installs `requirements-dev.txt`**: `.github/workflows/ci.yml` previously only `pip install`-ed `requirements.txt`, so dev-only pins (pylint/astroid, bandit, mypy stubs) were absent from the CI environment — any test exercising a dev-only import would `ImportError` in CI while passing locally. Added an optional `pip install -r requirements-dev.txt` block guarded by `[ -f ... ]` so CI stays green on branches without the dev manifest

### Fixed

- **Visible `.sp-error` banner surfaces silent playback failures (#65 defensive layer)**: `library/web-v2/js/shell.js`'s player bar now renders an i18n-translated error under the author line whenever `Audio.play()` rejects or the `<audio>` element raises a `MediaError`. Maps `DOMException.name` (`NotAllowedError → player.error.gestureLost`, `NotSupportedError → player.error.codecUnsupported`) and `MediaError.code` 1–4 (`aborted` / `networkFailed` / `decode` / `codecUnsupported`) to 7 new flat-dotted catalog keys in `en.json` + `zh-Hans.json`. `Dockerfile` now `COPY`s `library/locales → /app/locales` so the containerized `i18n.py` (`/app/backend/i18n.py`, `parent.parent = /app`) can resolve the catalog inside the image — without this, `t()` would have echoed raw dotted keys like `player.error.gestureLost` to a listener's screen. BrowserStack repro harness gains `--search` to filter the lazy-rendered library grid before looking for a specific `--book-id` (iOS viewport virtualizes off-screen cards). `shell.css` / `shell.js` cachebusts bumped to `v=1776743877`
- **Announcement banner + library toolbar compacted for phone viewports (#67, #69)**: `library/web-v2/css/feature-announce.css` adds a `≤768px` media query that collapses the announcement to a one-line bilingual headline plus dismiss — the full banner ate ~570px on a 412px-wide Pixel 10 Pro XL (virtually a whole viewport) and pushed book cards below two full scrolls. Mobile now shows only the EN + zh-Hans headlines (~`0.85rem` / `0.95rem`), hides the bilingual body, feature-pill row, gold rule lines, and vertical dividers, and gives dismiss a larger tap target — recovers ~430–490px so the library grid is reachable in the first viewport after header+marquee. `library/web-v2/css/responsive.css` hides `.author-controls` / `.narrator-controls` pill groups on phone portrait, flex-wraps the author+narrator search rows side-by-side, and compacts `#top-pagination` to prev / current / next only (ellipses and middle numbers hidden). Cachebusts `library.css` (for `responsive.css` import) and `index.html` (for `library.css` + `feature-announce.css`) to `v=1776742848`
- **`MagicMock.call_args` race in `wait_for_thread_completion`**: CPython's `MagicMock._increment_mock_call` sets `self.called = True` *outside* the internal `NonCallableMock._lock` but assigns `self.call_args` *inside* the lock. Under concurrent load (daemon worker thread writing the mock vs. polling test thread, coverage instrumentation amplifying GIL contention), a poller reading `.called` and `.call_args` back-to-back can observe `.called == True` while `.call_args` is still `None`. The helper returned `True` in that window and the caller's next line — `mock.complete_operation.call_args[0][1]` — crashed with `TypeError: 'NoneType' object is not subscriptable`. Surfaced as `test_genre_sync_dry_run_would_update` failing ~40% of the time under the full 4626-test suite while passing 100% in isolation. `wait_for_thread_completion` now requires BOTH `.called` AND `.call_args is not None` before declaring completion — matches the invariant every caller relies on when dereferencing `call_args[0][1]` on the next line. Also adds an `expect=("complete"|"fail"|None)` parameter that converts the prior silent either-or race (which hid the underlying failure as an unrelated `TypeError`) into a loud diagnostic `AssertionError` naming which tracker method the worker actually invoked. Mechanically annotated 72 call sites across four extended test modules based on each test's subsequent assertion. Verified: 8 consecutive full-suite runs (4626 tests each) pass 100%; `P(8/8 green under prior 40% flake rate) = 0.6^8 = 0.017`
- **Proxy log noise from `BrokenPipeError` / `ConnectionResetError`**: `library/web-v2/proxy_server.py` treated mid-response client disconnects (iOS Safari backgrounding, tab close, navigation) as unhandled `Exception`s — full traceback logged, then `send_error(500)` attempted on a dead socket, polluting `journalctl -u audiobook-proxy` and triggering false-alarm 500 cascades in background monitors. Both exception classes are now caught explicitly before the generic handler: a single info line is logged without traceback and no response write is attempted on the closed socket
- **Behavioral proof of v8.3.6 streaming threshold-cap fix**: iOS autoplay policy prevents Selenium-driven BrowserStack harnesses from exercising `HTMLMedia.play()` (synthetic `dispatchEvent` clicks do not satisfy WebKit's user-activation gate), leaving the v8.3.6 cap at `library/web-v2/js/streaming-translate.js:534` without behavioral proof on real iOS. `library/tests/test_streaming_threshold_cap.py` loads the shipped JS source, extracts the threshold expression, and runs it through a Node subprocess with synthetic `(completed, total, rawThreshold)` inputs — asserts the reported regression case (`total=5, raw=6 → threshold=5 → STREAMING`), edge cases (tiny chapters, unknown totals), and `grep`-asserts the cap at lines 273/339 remains in source to catch future rollbacks. 8 tests, 0.16s
- **Bilingual `pairVttCues` test aligned with v8.3.3 src-stub synthesis**: `test_target_only_is_dropped` asserted that empty-src + orphan-tgt returned `[]`, but v8.3.3 task #25 intentionally changed `pairVttCues` to synthesize empty-text source stubs so pre-v8.3.2 chapters missing `source_vtt_content` still render the 双语文字记录 panel. Replaced with `test_target_only_synthesizes_source_stubs` (explicit proof that each orphan target cue produces a synthetic source stub with matching timing and empty text) and `test_both_empty_still_empty` (double-empty input returns `[]`)
- **Stray `f""` with no placeholders in `playwright_ios_repro`**: the `TOTP generated (rotates every 30s)` log line was an `f`-string with no placeholders — ruff `F541` / pylint `W1309`. Replaced with a plain string literal
- **Bilingual transcript side-panel — target language on top, auto-scroll anchors on target, user scroll no longer snaps back**: `library/web-v2/css/i18n.css` flips the mobile media query `@media (max-width: 720px)` from `flex-direction: column` to `flex-direction: column-reverse` so the target-language column (中文) renders visually above the source column (原文) without changing DOM order — on mobile single-column the reader's primary language leads, matching the desktop side-by-side layout's implicit Y-alignment. `library/web-v2/js/subtitles.js::highlightTranscriptCue` now prefers the `.col-target` match as the `scrollIntoView` anchor (both columns share the same Y-offset on desktop so either works; on mobile this centers the reader's language instead of the source). A `_userScrolledAt` timestamp captured on `touchstart` / `wheel` / `pointerdown` inside `#transcript-content` suppresses auto-scroll for `USER_SCROLL_PAUSE_MS` (4 s) after any user-initiated scroll, so reading ahead or looking back no longer snaps to the playhead on the next `timeupdate`. Cachebusts `i18n.css` + `subtitles.js` to `v=1776891943` in `shell.html` and `index.html`
- **Bandit B608 + Semgrep ERROR suppressions relocated to correct line per tool scoping**: 17 Bandit B608 MEDIUM findings and 5 Semgrep ERROR findings persisted despite existing `# nosec B608` / `# nosemgrep` comments because both tools scope suppressions to the exact source line of the flagged AST node — the f-string literal — not the surrounding `.execute(` call. Moved all suppressions to the f-string line with justifications pointing at the allowlist source (code-defined dict `_RELATED_TABLES`, literal tuple `("authors","narrators")`, `VALID_STATUSES`/`VALID_PRIORITIES` regex validation, `ALLOWED_LOOKUP_TABLES` whitelist check) plus proof that every value is parameter-bound via `?`. Files touched: `admin_activity.py`, `admin_authors.py`, `roadmap.py`, `utilities_crud.py`, `import_to_db.py`, `migrations/migrate_to_normalized_authors.py`, `scanner/utils/db_helpers.py`, `scripts/cleanup_audiobook_duplicates.py`, `scripts/find_duplicates.py`, `scripts/populate_sort_fields.py`. Post-fix: Bandit 0 HIGH / 0 MEDIUM, Semgrep 0 ERROR
- **Broken MD051 link fragments in `docs/MULTI-LANGUAGE-SETUP.md`**: TOC entries at lines 13–14 referenced stale anchors `#vastai-gpu-for-whisper-stt-and-xtts-tts` and `#runpod-serverless-gpu` — the actual `###` headings were renamed to `Serverless Whisper STT (RunPod and Vast.ai — peer providers)`, `Vast.ai XTTS (Voice-Cloning TTS)`, and `Optional RunPod XTTS endpoint`. TOC now matches the slugified heading IDs; `markdownlint` is silent on this file
- **Python 3 `except A, B:` alias-binding bug purged codebase-wide (59 sites across 38 files)**: Python 3 silently parses `except ValueError, TypeError:` as `except ValueError as TypeError:` — it binds the exception object to a local variable named `TypeError`, shadowing the built-in class. The `TypeError` exception is NOT also caught; any real `TypeError` raised inside the `except` block escapes unhandled. This is Py2 syntax that Python 3 accepts with different semantics — no warning, no error. Phase 6 of the prior audit caught and fixed 2 sites in `streaming_translate.py` (discovered via CodeQL on that file); a follow-up audit pass surfaced **59 more sites** across `library/backend/api_modular/*` (admin_activity × 6, user_state × 5, utilities_system × 6, utilities_db × 2, translations × 3, maintenance, `__init__`, duplicates, auth_registration, utilities_conversion × 2, maintenance_tasks/db_vacuum, utilities_ops/{hashing, library, `_subprocess`}), `library/scanner/metadata_utils` × 3, `library/web-v2/proxy_server`, `library/common`, `library/localization/stt/local_gpu_whisper`, `library/backend/migrations/backfill_asins`, `library/scripts/*` (populate_sort_fields, librivox_downloader, google_play_processor × 3, backfill_enrichment, verify_metadata × 2, enrich_single × 3, enrich_from_isbn, enrich_from_audible, enrichment/{provider_audible, provider_google, provider_openlibrary}), and two `library/tests/*` files (conftest, test_auth_email_and_config, test_player_navigation_persistence). All converted to the correct `except (A, B):` parenthesized-tuple form. New `library/tests/test_no_py2_except_comma.py` guards against regression with three checks: a whole-tree scan that fails on any new `except A, B:` outside tuple form, plus two meta-tests that verify the regex matches known-bad patterns (including dotted namespaces like `subprocess.TimeoutExpired` and `urllib.error.URLError`) and doesn't false-match the correct parenthesized form. Behavior delta on existing tests: **zero** — because Python 3 was already silently catching only the first exception, and no test exercised the (unreachable) fallthrough from the silently-alias-bound second class. Full pytest suite went 4,691 → 4,694 (+3 guard tests), 88 skipped unchanged, 0 failed, 0 errors
- **`audiobooks` service account UID/GID canonicalized to 935/934 across all environments**: `install.sh` previously created the `audiobooks` user with `useradd --system` (no explicit UID), letting each distro pick from its `--system` range — yielding UID 935 on the prod host, UID 951 on QA/dev VMs, and UID 1000 baked into the `Dockerfile`. When the Docker container bind-mounts host volumes (`/var/lib/audiobooks/docker-data`, `/srv/audiobooks/Library`, `/srv/audiobooks/Supplements`), the UID mismatch makes the container treat existing host files as alien — triggering the Dockerfile's scanner init path on every restart (~45-min cold-boot against a 2,000-book library), and producing new files the host service account can't read back. `install.sh` now creates the user/group with explicit `--uid 935 --gid 934` (emitting a WARN-and-continue instead of failing if an existing install has a different UID, since renumbering files in-place is a separate migration), and refuses to proceed if UID 935 or GID 934 are claimed by a different account on the host. `Dockerfile` hardcodes the same `--uid 935 --gid 934` so container-side bind mounts inherit host chown stamps without translation. New helper `scripts/migrate-audiobooks-uid.sh` realigns existing installs to canonical: stops `audiobook.target`, runs `usermod -u` + `groupmod -g`, `chown -R` every file in `/opt/audiobooks`, `/etc/audiobooks`, `/var/lib/audiobooks`, `/srv/audiobooks` from the old UID/GID to the canonical values, then restarts services. Supports `--dry-run` for preview. QA (UID 951 → 935), dev VM (UID 951 → 935), and the Docker container's next build (UID 1000 → 935) all realign via this script after upgrade
- **`transfer.py` export/import preserves streaming-audio + chapter-audio file contents across books**: `library/localization/transfer.py::_write_tarball` previously used flat arcnames (`audio/{basename}` for chapter audio, `audio/streaming/{basename}` for segments) — every book's consolidated `chapter.webm` collided to one tar entry and thousands of streaming segments named `seg0000.webm` / `seg0001.webm` across books all overwrote each other in the tarball. On a real QA export (1,465 `completed` streaming segments), only ~232 distinct files reached the tar; the other ~85% were silently discarded. Fixed: arcnames now nest by `(audiobook_id, chapter_index, locale, segment_index)` — `audio/streaming/<id>/ch<NNN>/<locale>/seg<NNNN>.<ext>` and `audio/chapter/<id>/ch<NNN>/<locale>/chapter.<ext>`. Import reconstructs the nested arc key, extracts to the target env's streaming-audio dir at a path using the **remapped** audiobook_id (`<streaming-audio-dir>/<new_id>/ch<NNN>/<locale>/seg<NNNN>.<ext>`), and writes that prod-local path into `streaming_segments.audio_path`. Extensions (`.opus` vs `.webm`) preserved from source so codec detection keeps working on the target. Import also accepts legacy flat-format archives (falls back to `audio/streaming/{basename}` when the nested arcname isn't present) so in-flight tarballs from pre-fix `transfer.py` still import correctly — just with fewer files surviving. `test_localization_transfer.py` adds 3 regression tests: `test_streaming_segments_no_basename_collisions` (12-segment matrix across 2 books × 2 chapters × 3 segments, asserts all 12 distinct tar entries + all 12 files arrive on target with correct contents and remapped audiobook_ids), `test_chapter_audio_no_basename_collisions` (two books each with `chapter.webm` both survive), `test_import_accepts_legacy_flat_arcnames` (backward compat)
- **CodeQL path-injection + log-injection defense in streaming pipeline**: `library/backend/api_modular/streaming_translate.py` adds a general `_safe_join_under(base, *parts)` helper that resolves the target and verifies `is_relative_to(base)` before returning — used at the chapter-audio consolidation output (`<streaming-audio-root>/<book_id>/ch<NNN>/<locale>/chapter.webm`). The `/api/translate/chapter-complete` worker callback now runs `translated_vtt_path` and `source_vtt_path` through a local resolver that rejects any path outside `_streaming_subtitles_root` with HTTP 400, matching the pre-existing `_validate_audio_path` pattern — prevents a compromised worker from persisting DB rows that point at arbitrary filesystem locations. All `logger.*` call sites that interpolated tainted-flow values now cast ints with `int(...)` and route strings through the existing `_safe_log_value`, satisfying CodeQL `py/log-injection`. Also fixes two latent exception-handler bugs where `except ValueError, OSError:` / `except OSError, ValueError, subprocess.TimeoutExpired:` were parsed as alias bindings (Py2 syntax), not tuples — parenthesized so real `OSError` / `subprocess.TimeoutExpired` are actually caught. `docker/whisper-server/whisper_server.py:94` wraps `size` in `int(...)` for the same reason. `library/web-v2/proxy_server.py` partial-SSRF flagged at line 414 dismissed as a false positive — host is hardcoded `127.0.0.1:$API_PORT`, path is CRLF/null-stripped and allowlist-matched, netloc is re-verified against a hardcoded expected value before `urlopen`. Test fixture path regression fixed in `library/tests/test_streaming_priority_queue.py` (relative `open("library/backend/schema.sql")` → `Path(__file__).parent.parent / "backend" / "schema.sql"` so it works under `pytest library/`); `test_streaming_translate.py::test_chapter_insert_writes_subtitles_and_audio` updated to use VTT paths inside `AUDIOBOOKS_STREAMING_SUBTITLES_DIR` instead of `/tmp/*.vtt`
- **Coverage restored for phase-6 security helpers**: the path-injection + log-injection hardening added `_safe_join_under` and expanded `_validate_audio_path` / `chapter-complete` with new rejection branches but shipped with zero direct unit tests — `streaming_translate.py` coverage dropped from 89% to 82% after phase 6. Added `TestSafeJoinUnder` (10 tests: happy-path single/multi/numeric components, parent traversal, nested traversal, absolute-path reset, null-byte in first/later component, dotted filename, resolved-path identity), `TestValidateAudioPath` (6 tests: `None` passthrough, `_streaming_audio_root=None` rejection, absolute/relative inside-root acceptance, outside-root rejection, traversal rejection via `monkeypatch`), and 4 new `TestChapterComplete` tests covering HTTP-400 rejection of `audio_path` outside root, `translated_vtt_path` outside root, `source_vtt_path` outside root, and null-byte VTT paths that raise `OSError` during `Path.resolve()`. Net +20 tests; `_safe_join_under` goes from 0% → 100% coverage; chapter-complete path-rejection branches now exercised
- **Stale legacy translation-queue failures no longer surface as "字幕生成失败" toasts on first book-open**: `library/localization/queue.py::get_book_translation_status` now collapses `pending` / `processing` / `failed` rows on non-English locales to a new `{"state": "deferred", "reason": "streaming_pipeline"}` payload, masking pre-streaming-era batch-pipeline crashes from the UI. The legacy worker hasn't drained the queue for months — all 1,844 `translation_queue` rows on QA were stamped `failed` with `"No STT provider configured"` on 2026-04-19 — so every first-open of an untranslated zh-Hans book was rendering that stale error via `subtitles.js::renderGenStatus`'s `phase === "error"` branch. `subtitles.js::showGenBanner` + `startGenPoll` add explicit `state === "deferred"` handlers that call `hideGenBanner()` without polling or auto-queueing; `streaming-overlay.js` remains the canonical progress surface for streaming-supported locales. Completed legacy rows still pass through unchanged (legitimate VTT-on-disk cases). `'en'` locale is exempt — STT failures for English are real, not stale. `test_localization_queue_coverage.py` adds 4 regression tests covering failed / pending / completed non-en and completed en passthrough. Cachebusts `subtitles.js` to `v=1776894450` in `shell.html`
- **Docker: `docker-compose.yml` image tag synced to 8.3.7**: `ghcr.io/theboscoclub/audiobook-manager` was pinned to `8.3.1` — users pulling the compose file would receive a four-patch-release-old image instead of the current release
- **Docker: `python:3.14-slim` base digest refreshed + residual CVEs documented**: `Dockerfile` `FROM` digest updated from `sha256:bc389f7d` (2026-04-16) to `sha256:3989a23f` (2026-04-22); base-image CVE delta: **15 CRIT / 62 HIGH → 0 CRIT / 6 HIGH**. Full application image delta (python base + ffmpeg/mesa/mbedtls apt deps): 15 CRIT / 62 HIGH → 15 CRIT / 60 HIGH. Remaining 15 CRIT are in `ffmpeg` (`CVE-2026-40962` — fix deferred by Debian), Mesa libgbm (`CVE-2026-40393` — no GPU in container), and mbedTLS (`CVE-2026-34873`, `CVE-2026-34875` — not our TLS stack; OpenSSL is). All residuals are `fix_deferred` or `affected` with no Debian Trixie patch available as of 2026-04-22; full acceptance rationale documented in `Dockerfile` comment block. `ARG APP_VERSION` default updated from stale `8.3.2` → `8.3.7`

## [8.3.6] - 2026-04-20

### Added

- **On-device debug overlay for Chrome iOS / Safari iOS diagnostics**: `library/web-v2/js/debug-overlay.js` surfaces a fixed-position QA panel (activated by `?debug=1`, persists in `localStorage.debugOverlay`) that mirrors DevTools signals end users on iOS cannot see otherwise — MSE codec support matrix, `window.streamingTranslate` state snapshot, `<audio>` element readyState/networkState/currentSrc, and the tail of a rolling event log fed by `window.__debugLog(kind, payload)`. Carries `translate="no"` so Chrome iOS's Google Translate overlay doesn't mangle the snapshot text on a listener's screenshots. Loaded from `shell.html` with `data-cfasync="false"` so Cloudflare Rocket Loader can't defer it past the moments we need to capture

### Fixed

- **Streaming stuck on spinner for chapters with fewer than 6 segments**: `library/web-v2/js/streaming-translate.js::onBufferProgress` compared `completed >= threshold` using an uncapped `threshold` (`data.threshold || BUFFER_THRESHOLD` where `BUFFER_THRESHOLD = 6`). For any chapter whose segment count is less than 6 (e.g. a short opener at ~150 s yielding `total: 5`), the condition `completed >= 6` can never be true — the BUFFERING → STREAMING transition only fires via `onChapterReady` (full consolidation), and until then the user sees 排队中 / "queueing" for the full chapter. Capped `threshold = total > 0 ? Math.min(rawThreshold, total) : rawThreshold` to match the cap pattern already in place at `updateProgress()` and the phase/message branch. Surfaced on a listener's zh-Hans prod demo (Book with `total=5, threshold=6` → 5-minute spinner before consolidation kicked it loose)
- **Cachebust stamps bumped** on `shell.html`/`index.html`/`utilities.html` `?v=` query strings so the patched `streaming-translate.js` and new `debug-overlay.js` bypass browser/CDN caches on upgrade. Manual bump pending Task #51 (automated bump in `upgrade.sh`/`install.sh`)

## [8.3.2] - 2026-04-20

### Added

- **Streaming translation worker systemd unit**: new `audiobook-stream-translate.service` runs `scripts/stream-translate-worker.py` continuously as `audiobooks:audiobooks`. Wired into `audiobook.target`, `scripts/install-manifest.sh`, `install.sh`, and `upgrade.sh`. Enforced by `library/tests/test_stream_translate_wiring.py` per `.claude/rules/upgrade-consistency.md`
- **Three-tier priority queue for seek-beyond-buffer**: P0 fills ~3 min forward of cursor, P1 continues forward chase to chapter end, P2 back-fills the gap between prior translated tail and cursor. `handle_seek_impl` and `stop_streaming_impl` implement the model; worker claim order already orders by priority
- **Per-segment Chinese TTS** (edge-tts, `zh-CN-XiaoxiaoNeural`, CPU): worker produces `streaming-audio/<book>/ch<NNN>/<locale>/seg<NNNN>.opus` per segment; chapter-level consolidation concatenates segments into `chapter_translations_audio` via ffmpeg concat demuxer
- **MSE-based player audio swap**: `MediaSource` + `SourceBuffer` chain feeds per-segment opus audio for seamless playback; English `<audio>` element pauses when the Chinese pipeline is live
- **`/streaming-audio/<book>/<ch>/<seg>/<locale>` API route** with path-traversal guard, locale whitelist, and `Range` request support
- **Phase reporting**: `_derive_phase()` returns `idle|warmup|gpu_provisioning|buffering|streaming|error`; included in session response and `buffer_progress` WebSocket events
- **Polling fallback** when WebSocket disconnects or misses events (3 s cadence)
- **Bilingual navigable side panel**: source (en) + target (zh-Hans) cue pairs side-by-side; click-to-seek; current cue highlighted on `timeupdate`. Panel evolved from the existing `#transcript-panel` into a two-column layout; pairs cues by monotonic time-window overlap (`pairVttCues`) to handle 1:1, 1:n, and n:1 translation merges/splits
- **Dual-provider serverless STT dispatch**: `library/localization/pipeline.py::_remote_stt_candidates(workload)` routes transcription calls to RunPod and/or Vast.ai serverless endpoints with asymmetric min_workers (STREAMING warm pool `min_workers>=1` for real-time latency, BACKLOG cold pool `min_workers=0` for cost). Providers are peers — selected per availability/price, not primary+fallback. `WorkloadHint` enum propagates the routing hint from callers (streaming worker, `batch-translate.py`) through the pipeline
- **i18n keys** for `streaming.phase.*` and `streaming.bilingual.*` in the two targeted locales (`en`, `zh-Hans`)
- **`streaming_segments.audio_path` consumed end-to-end**: the column was added by migration `data-migrations/003_streaming_segments.sh` in v8.3.1 but had no writer or reader; v8.3.2 is the first release where the worker writes per-segment opus paths and the `/streaming-audio` route reads them
- **`streaming_segments.source_vtt_content` column** (`library/backend/migrations/022_streaming_source_vtt.sql` + matching `data-migrations/006_streaming_source_vtt.sh`): persists the English (source) VTT next to the translated VTT for every streaming segment so chapter consolidation can write the bilingual pair into `chapter_subtitles`. Migration is idempotent (`PRAGMA table_info` check), boundary-gated (`MIN_VERSION="8.3.2"`), and runs automatically via `upgrade.sh::apply_data_migrations`
- **`POST /api/translate/segment-complete` accepts `source_vtt_content`**: worker callback now persists both VTTs in a single round-trip; backwards-compatible (the field is optional, legacy workers continue to populate translated-only)
- **`streaming_segments.retry_count` column** (`library/backend/migrations/023_streaming_retry_count.sql` + `data-migrations/007_streaming_retry_count.sh`, `MIN_VERSION="8.3.2"`, idempotent `PRAGMA table_info` guard): tracks per-segment retry attempts so transient STT/DeepL failures can be recovered instead of dead-lettered on first error

### Fixed

- **Streaming translation collapsed every book to a single chapter**: `streaming_translate.py::_get_chapter_count` resolved chapter counts via `translation_queue.total_chapters`, which is `0` for any book that has never been queued for translation. Downstream callers used `count or 1`, so a 24-hour book like *Sapiens* dispatched 1836 segments to chapter 0 with no chapter boundaries — the entire library became a single virtual chapter for streaming purposes. Replaced with `_resolve_chapter_count(db, audiobook_id)` whose resolution order is (1) in-process memo, (2) `audiobooks.chapter_count` column, (3) `ffprobe -show_chapters` on `audiobooks.file_path` with the result `UPDATE`d into the column for future calls. Chapters are a property of the audio file, not of a translation attempt — `chapter_count` now lives on the `audiobooks` table where it belongs. `request_streaming_translation` and `handle_seek` wrap the resolver in `try/except ValueError` and return HTTP 500 with sanitized logging when resolution fails (missing book row, missing `file_path`, ffprobe reports zero chapters)
- **`audiobooks.chapter_count` column** added by `data-migrations/004_audiobook_chapter_count.sh` (idempotent `ALTER TABLE` guarded by `PRAGMA table_info` check, `MIN_VERSION=8.3.2`). Scanner populates it at ingest via `metadata_utils.run_ffprobe()`'s new `-show_chapters` flag and the new `chapter_count` field on the metadata dict consumed by both `import_to_db.import_audiobooks` (bulk import) and `db_helpers.insert_audiobook` (single import). Existing rows backfill lazily on first streaming request — one `ffprobe` call per book, then never again
- **Upgrade installed new systemd units but never enabled them**: `upgrade.sh::enable_new_services` was gated on `MAJOR_VERSION=true`, so patch upgrades (e.g., 8.3.1 → 8.3.2) shipped new units (`audiobook-stream-translate.service`) that were copied into `/etc/systemd/system/` but never symlinked into `audiobook.target.wants/`. Services started this boot but evaporated after host reboot — the QA hostname returned Cloudflare 502 because nothing started at boot. Gate removed: `enable_new_services` now runs on every upgrade (it is idempotent). The function was also expanded to enable standalone units outside the target's `Wants=` set (`audiobook-enrichment.timer`, `audiobook-shutdown-saver.service`). `install.sh`'s enable loop gained `audiobook-shutdown-saver.service` for symmetry (latent reboot-time staging-flush bug fixed as collateral). Regression locked in by `library/tests/test_service_enablement_unconditional.py` (unconditional call, Wants= parser intact, standalone-timer coverage, install.sh parity, target Wants= census, unit-file sanity)
- **Caddy reverse-proxy template routed every hostname to Docker**: `caddy/audiobooks.conf` shipped a single `:8084` site pointing at `https://localhost:8443` (the Docker app port), so any Cloudflare tunnel ingress entry on any hostname silently landed on the Docker container rather than the native app — the opposite of the documented production architecture. Template rewritten to two sites (`:8084` → `__NATIVE_PORT__`, `:8085` → `__DOCKER_PORT__`) with `handle_errors 502 503` on both so a dead upstream returns the maintenance page instead of a raw connection error. `install.sh` and `upgrade.sh` substitute both placeholders from `AUDIOBOOKS_WEB_PORT` (native, default `8443`) and `AUDIOBOOKS_DOCKER_PORT` (Docker, default `8443`). Dual-stack hosts (QA) override `AUDIOBOOKS_WEB_PORT=8090` in `audiobooks.conf` so the two sites diverge (native `:8090`, Docker `:8443`); single-stack hosts keep both at `8443` with no behavioral change. Discovered when the QA hostname (meant to mirror production's native-app experience) was proven by curl fingerprinting to be hitting the Docker container all along
- **Streaming translation module never imported**: 7 `except ValueError, TypeError:` sites in `library/backend/api_modular/streaming_translate.py` used Py2 tuple syntax and raised `SyntaxError` at module load. Every `/api/translate/*` endpoint silently 404'd. All sites rewritten to `except (ValueError, TypeError):` with a regression test that asserts the module imports AND that no Py2 except-tuple syntax exists anywhere in the file
- **Upgrade left retired scripts on disk**: `upgrade.sh::upgrade_application` copies `scripts/` with a per-file `cp` loop (no `rsync --delete`), and `audit_and_cleanup` only had a hand-maintained allowlist in section (d) — not a diff against project `scripts/`. When Phase 3 retired `fleet-watchdog.sh`, `translation-check.sh`, and `translation-daemon.sh`, the files persisted in `/opt/audiobooks/scripts/` after upgrade on every existing install. Same class of bug as the systemd-enablement gap above: drift between what the project ships and what survives on installed systems. New section (g) in `audit_and_cleanup` diffs `${target}/scripts/` against `${PROJECT_DIR}/scripts/` and removes any file not present in the project (mirroring section (c) for systemd units), with an allowlist for root-level scripts that get copied into `target/scripts/` from the project root (`upgrade.sh`, `migrate-api.sh`). Regression locked in by `library/tests/test_upgrade_orphan_script_cleanup.py` (5 tests: diff mechanism, PROJECT_DIR consultation, root-level allowlist, per-removal logging, retired-script sanity)
- **Filesystem reconciler ran in report mode on every install and upgrade**: `install.sh` and `upgrade.sh` both invoked `scripts/reconcile-filesystem.sh` with `RECONCILE_MODE="${RECONCILE_MODE:-report}"`, so drift the reconciler was explicitly authored to remove (entries in `PHANTOM_PATHS`, legacy config overrides matched by `CONFIG_CANONICAL_DEFAULTS`, stale `__pycache__` trees) was only ever logged, never cleaned. QA surfaced this as two lingering empty phantom cover directories (`/opt/audiobooks/library/web-v2/covers`, `/opt/audiobooks/library/covers`) that survived every 8.x upgrade despite being in `PHANTOM_PATHS` since the manifest landed. Both invocation sites now default to `enforce` — the whole point of those manifest arrays is "this must not survive" so report-only was never the right default. Operators can still opt in to a read-only audit via `RECONCILE_MODE=report ./upgrade.sh ...`. The reconciler itself keeps defaulting to `report` when invoked directly (`bash scripts/reconcile-filesystem.sh`) so ad-hoc debugging runs don't mutate state. Regression locked in by `library/tests/test_install_manifest_reconciler.py::test_invoker_defaults_to_enforce_mode` parametrized over both scripts
- **Translated playback halted at end of chapter 0**: `library/web-v2/js/shell.js`'s `<audio>`-`ended` handler stopped at the first translated chapter because it only knew about a single `translated-audio` URL. `playBook` now sorts the full `translatedEntries` payload by `chapter_index` and stores it on the controller, and the `ended` handler walks `translatedChapterIdx` forward, swaps `audio.src` to `/translated-audio/{next}/{locale}`, reloads subtitles for the new chapter, and `await play()`s. `subtitles.load(...)` is invoked with the actual first `chapter_index` from the sorted list rather than a hard-coded `0`, so books whose first translated chapter is non-zero (delayed translation, partial coverage) load the right cues
- **Bilingual transcript panel (双语文字记录) rendered empty after streaming consolidated**: the streaming worker only ever wrote translated VTT into `streaming_segments.vtt_content`, so when `_consolidate_chapter` promoted a fully-streamed chapter into `chapter_subtitles`, the source-language ('en') row was never created and the bilingual side panel had nothing to pair against the translated cues. Fix is two-sided: (1) backend captures both VTTs (`scripts/stream-translate-worker.py` returns `(source_vtt, translated_vtt)`, `streaming_segments.source_vtt_content` stores English alongside the translation, `_consolidate_chapter` builds two consolidated VTTs via a `_merge_segment_vtts(column)` inner helper and writes both translated + 'en' rows mirroring the chapter-complete prefetch pattern at `streaming_translate.py` lines 1217-1223); (2) frontend defends against legacy chapters (consolidated before this fix shipped) where the 'en' row may still be missing — `library/web-v2/js/subtitles.js::pairVttCues` synthesizes blank source stubs `{startMs, endMs, text: ""}` per target cue when `src.length === 0 && tgt.length > 0` so the panel renderer creates both columns and click-to-seek still works on the translated side
- **Streaming bitmap returned `all_cached: true` alongside `total: 0`**: `library/backend/api_modular/streaming_translate.py::_get_segment_bitmap` short-circuited on cached subtitles before counting `streaming_segments` rows, so progress consumers received a contradictory shape (player code defensively read `bitmap.completed.length` from a string `"all"`, polling fallback couldn't decide whether to keep watching). Refactored to always count rows, then derive `streaming_done = (total > 0 and len(completed) == total)` and `batch_cached = _has_cached_subtitles(...)` independently. New `cache_source` field — `"batch"` / `"streaming"` / `"both"` / `"none"` — gives operators a clear diagnostic of which pipeline produced the playable artifacts. `all_cached = batch_cached or streaming_done` keeps the existing frontend contract (`streaming-translate.js:321` only reads `all_cached`) intact while making the underlying counts honest. Locked in by `library/tests/test_streaming_translate.py::TestGetSegmentBitmap` (6 tests covering each `cache_source` combination)
- **Reverse proxy swallowed upstream 500s with no traceback**: `library/web-v2/proxy_server.py` had a bare `except Exception as e: self._send_json_error(500, "Internal Server Error", str(e))` that returned a generic 500 to the client and logged nothing — when a proxied API endpoint raised, journalctl showed only the request line, never the upstream cause. Both `URLError` (503 Service Unavailable) and bare `Exception` (500) handlers now emit a `[PROXY]`-prefixed `log_message` with `traceback.format_exc()` for the unhandled case before sending the JSON response, so silent 500s become diagnosable in `journalctl -u audiobook-proxy`
- **Failed streaming segments never retried**: `scripts/stream-translate-worker.py`'s exception handler flipped a segment straight from `state='processing'` to `state='failed'` on the first error — a transient RunPod timeout or DeepL 503 permanently dead-lettered that window of audio, leaving a gap in the cursor buffer the user could never recover from without re-requesting the entire session. Worker failure path now uses an atomic SQL `CASE` — if `retry_count + 1 < 3`, requeue to `state='pending'` with `retry_count = retry_count + 1` and clear `worker_id` + `started_at` so another worker can claim it; if already at 3, promote to `state='failed'`. `claim_next_segment` skips rows where `COALESCE(retry_count, 0) >= 3` via `LEFT JOIN` defense-in-depth, so exhausted rows can't re-enter the claim pool even if a stale worker somehow flips them back
- **`streaming_segments.error` column never populated**: the column existed since v8.3.1 but no code path ever wrote to it — operators debugging a stuck session had to grep journalctl for worker logs, which rotate. Worker exception handler now persists `f"{type(e).__name__}: {e}"[:500]` into the column in the same `UPDATE` that decides requeue-vs-dead-letter, so post-mortem of any failed segment is one `SELECT id, error, retry_count FROM streaming_segments WHERE state='failed'` away
- **Frontend showed buffering spinner on terminal error**: `library/web-v2/js/streaming-translate.js::onBufferProgress` ignored `data.phase === "error"` (the backend signals this via `_derive_phase()` when `failed > 0`), so after a session's segments exhausted retries the UI kept spinning indefinitely with no user-visible indication anything had gone wrong. New branch in `onBufferProgress` surfaces `t("streaming.phase.error")` as the overlay message, updates the progress meter one last time, then collapses to `IDLE` after 3 s via `setTimeout(enterIdle, 3000)`. Copy updated in `library/locales/en.json` and `library/locales/zh-Hans.json` from the old optimistic "retrying…" text to terminal-semantics "Translation error — please try again" / "翻译出错——请重试" (the old copy accurately described `phase=error` as transient back when retries didn't exist; now that phase=error is reached only after three exhausted attempts, the copy had to match the new semantics)
- **Tab close / player close / book switch did not drain streaming session**: streaming sessions owned GPU warm-pool time and DeepL character quota — if a user closed the tab, clicked the player's `sp-close` button, triggered MediaSession stop, or switched to a different book, the backend worker kept claiming pending segments for a session no user would ever consume. New `drainStreaming(useBeacon)` helper in `streaming-translate.js` posts to `/api/translate/stop` via `navigator.sendBeacon` (unload path, survives page tear-down) or `fetch({keepalive:true})` (interactive path). `window` listeners (`pagehide`, `beforeunload`) fire the beacon variant; `shell.js::close()` and `shell.js::playBook()` (on book-id change) fire the fetch-keepalive variant. Exposed as `window.streamingTranslate.drain` for future callers
- **`/api/translate/stop` did not actually stop the worker**: `library/backend/api_modular/streaming_translate.py::stop_streaming_impl` flipped pending rows from `priority=1` to `priority=2` — the worker's `ORDER BY priority ASC` claim would still pick them up just as readily, the downgrade was a no-op dressed as a stop. Replaced with `DELETE FROM streaming_segments WHERE session_id=? AND state='pending'` so the rows are physically gone from the claim pool. In-flight `state='processing'` rows are left alone (the worker will finish or fail them organically; the retry-count logic now handles the fail case correctly). Defense-in-depth: `claim_next_segment`'s `LEFT JOIN streaming_sessions` filters out rows whose session `state IN ('stopped', 'cancelled', 'error')` — even if something somehow re-inserts pending rows under a stopped session, the worker will skip them
- **`data-migrations/*.sh` function-pattern scripts silently no-op'd during upgrade and fresh install**: migrations 003 (`streaming_segments`), 006 (`streaming_source_vtt`), and 007 (`streaming_retry_count`) each define a `run_migration()` bash function and rely on the dispatcher to invoke it after sourcing. Both `upgrade.sh::apply_data_migrations` and `install.sh`'s data-migration loop did `source "$migration"` without calling the function — `source` runs top-level commands but does NOT call defined functions. Result: QA upgrades ran the dispatcher, logged "Applied: N/N migrations", and left the `streaming_segments` table missing the expected columns. First streaming request after the upgrade crashed the worker with `sqlite3.OperationalError: no such column: s.retry_count`, dead-lettering the entire session. Both dispatchers now `declare -F run_migration` after sourcing; if the function exists they invoke it and `unset -f run_migration` to prevent cross-migration contamination (if migration N defines the function but N+1 doesn't, N+1 must not inherit N's logic). Idempotent: migrations already use `PRAGMA table_info` guards, so re-running a successful migration is a no-op. Also supports the legacy top-level-command pattern (migrations 001, 002, 004, 005) unchanged — if `run_migration` isn't defined, only the `source` side runs
- **`upgrade.sh` no-updates branch did not run data migrations**: when `check_for_updates` reported "already at target version", the early-exit path ran `apply_schema_migrations` but skipped `apply_data_migrations`, so a re-run upgrade couldn't recover from a prior silent no-op. Early-exit path now runs both dispatchers — re-running `./upgrade.sh` against the same version is now a recovery mechanism that brings the DB fully into spec
- **Test harnesses couldn't source `upgrade.sh` without triggering arg-parsing**: added `UPGRADE_SH_SOURCE_ONLY=1` guard that returns (when sourced) or exits 0 (if invoked directly) before the arg-parser runs, enabling white-box testing of individual functions. Used by the new regression test `library/tests/test_upgrade_data_migration_dispatch.py` which forges a pre-fix `streaming_segments` shape, invokes `apply_data_migrations`, and asserts `retry_count` is actually added. Mutation-proven: the test fails on a pre-fix snapshot of the dispatcher and passes on the current code
- **`apply_data_migrations` now honors `DB_PATH` env var**: precedence is explicit `DB_PATH` > `/etc/audiobooks/audiobooks.conf::AUDIOBOOKS_DATABASE` > `${AUDIOBOOKS_VAR_DIR}/db/audiobooks.db` fallback. Lets test harnesses and operators target a specific DB without editing the host conf

### Removed

- **Dedicated-instance Vast.ai Whisper path**: retired `library/localization/stt/vastai_whisper.py` (`VastaiWhisperSTT`), `AUDIOBOOKS_VASTAI_WHISPER_HOST`/`PORT` env vars, `scripts/translation-daemon.sh`, `scripts/fleet-watchdog.sh`, `scripts/translation-check.sh`, `scripts/teardown-gpu.sh`, `systemd/audiobook-translate.service`, `systemd/audiobook-translate-check.{service,timer}`, `systemd/audiobook-fleet-watchdog.{service,timer}`, `etc/translation-env.sh.example`, `docs/GPU-FLEET-OPS.md`, and the `--vastai-host` flag on `scripts/batch-translate.py`. STT now runs exclusively through the dual-provider serverless pipeline (RunPod + Vast.ai serverless endpoints). Operators migrating from dedicated instances should configure `AUDIOBOOKS_VASTAI_SERVERLESS_API_KEY` + STREAMING/BACKLOG endpoint pairs — see `docs/SERVERLESS-OPS.md`. Explicit `STT_PROVIDER=vastai` now raises a migration error pointing at `vastai-serverless`. The `audiobook-translations` CLI wrapper no longer exposes `start`/`stop`/`check` subcommands (there is no dedicated translation daemon to manage); it retains pause/resume/status/report/export/import against `audiobook-stream-translate.service` and the `translation_queue` table
- **`audiobook-translations` daemon-lifecycle subcommands**: removed `start`, `stop`, `check`, `--aggressive`, and `--no-ensure` — the retired dedicated-instance topology they managed no longer exists. Backlog drainage is now on-demand via `scripts/batch-translate.py` against serverless STT endpoints

### Security

- **`/streaming-audio` path-traversal guard**: resolve candidate via `Path.resolve()`, require the configured audio root to appear in `candidate.parents` or return `403`

## [8.3.1] - 2026-04-16

### Added

- **Local-GPU hardware compatibility guidance and cautionary tale**: `README.md` "Optional: Local GPU Transcription" and `docs/MULTI-LANGUAGE-SETUP.md` "Local GPU (Optional)" now carry a hardware compatibility matrix (✅ NVIDIA + CUDA, ✅ enterprise AMD Instinct/ROCm, ⚠️ consumer AMD Radeon RDNA 2/3 + ROCm known-unstable, ❌ integrated/low-VRAM) and the maintainer's first-person cautionary tale — an AMD Radeon 6800 XT + ROCm Whisper inference job crashed the host, wiped UEFI/BIOS configuration, and corrupted the on-disk working tree (recovered only because the project was pushed to GitHub). The maintainer does not have and cannot afford a known-good local AI GPU, so remote GPU (Vast.ai / RunPod) is the only path tested end-to-end
- **RDNA 2/3 runtime warning in `extras/whisper-gpu/setup.sh`**: the setup script now inspects the detected GPU name via `torch.cuda.get_device_name(0)` and, if it matches consumer Radeon RDNA 2/3 patterns (RX 66xx–69xx, 77xx–79xx, 7900 variants), prints the cautionary tale and requires an explicit `y` confirmation before installing the systemd service. The warning points at `docs/MULTI-LANGUAGE-SETUP.md` for the full context
- **Hardware Requirements section in `README.md`**: new top-level section with minimum/recommended CPU/RAM/disk/network/OS matrix and an "Optional: local GPU transcription" sub-matrix (NVIDIA, consumer AMD with RDNA 2/3 cautionary tale, enterprise AMD, Apple Silicon, CPU-only). Explicitly frames the maintainer's rig as "one possible configuration" rather than a minimum or recommendation
- **Hardware Requirements section in `docs/ARCHITECTURE.md`**: mirrors the README matrix at architectural depth, and adds a "The maintainer's rig" paragraph that points to `docs/reference-system.yml` and the in-app About page. Renumbered the document's TOC to accommodate the new section between Prime Directive and Component Architecture
- **Reference System snapshot (`docs/reference-system.yml`)**: a script-generated, honest snapshot of the exact machine the project is developed and smoke-tested on. Shipped in the repo and copied alongside `VERSION` by `install.sh` and `upgrade.sh` so live installs can serve it without shelling out to detection tools
- **`scripts/collect-reference-system.sh`**: reproducible generator for `docs/reference-system.yml`. Collects CPU/RAM/storage/GPU/OS via `/proc`, `lscpu`, `lsblk`, `lspci`, and `/etc/os-release`, emits valid YAML, and is idempotent so the file can be regenerated on hardware changes
- **`GET /api/system/reference-system` endpoint (`library/backend/api_modular/utilities_system.py`)**: serves the installed copy of `docs/reference-system.yml` as `text/plain`, with a 404 fallback if the file is missing (fresh install without the optional snapshot). Enables the in-app About page to fetch and display the snapshot
- **About page "Reference System" section (`library/web-v2/about.html`, `css/about.css`)**: hidden by default; the page fetches `/api/system/reference-system` on load and reveals the section only on a successful fetch. Raw YAML is rendered in an Art Deco styled `<pre>` block (monospace body, gold left border) framed explicitly as "one possible configuration, not a minimum or recommendation", with a pointer back to the README Hardware Requirements
- **Containerized Whisper server (`docker/whisper-server/`)**: `Dockerfile` (NVIDIA CUDA 12.2 + cuDNN 8 base, `faster-whisper==1.0.3`, `large-v3` model pre-downloaded into the image so cold starts don't re-pull 5 GB) and `whisper_server.py` (Flask/Gunicorn endpoint used by the streaming-translation pipeline). Pairs with the streaming translation pipeline introduced in v8.3.0 so remote GPU workers can be spun up from an OCI image rather than hand-assembled on each Vast.ai/RunPod instance
- **Streaming translation design docs as PDFs**: `docs/STREAMING-TRANSLATION.pdf` (English) and `docs/STREAMING-TRANSLATION.zh-Hans.pdf` (Simplified Chinese) — the v8.3.0 streaming pipeline design rendered via pandoc + xelatex for sharing and archival

### Changed

- **`extras/whisper-gpu/setup.sh` is vendor-neutral**: header comments and prerequisite-install hints now cover both NVIDIA + CUDA and enterprise AMD + ROCm, not ROCm-only. The `torch.cuda.is_available()` check works for both stacks (PyTorch exposes ROCm through the `cuda` API on AMD)
- **`library/localization/stt/local_gpu_whisper.py` docstring is vendor-neutral**: removed hardcoded "AMD Radeon GPU" assumption — points at `docs/MULTI-LANGUAGE-SETUP.md` for supported hardware
- **`docs/ARCHITECTURE.md` STT provider table**: `Local GPU` row now cites supported hardware classes and flags consumer Radeon RDNA 2/3 as unsupported, linking to `docs/MULTI-LANGUAGE-SETUP.md#local-gpu-optional`
- **Test suite fail-fast on missing `VM_HOST` (`library/tests/conftest.py`, `test_backoffice_integration.py`, `test_auth_integration.py`, `test_auth_ui_e2e.py`, `test_player_navigation_persistence.py`)**: `VM_HOST` and `VM_NAME` no longer default to a specific maintainer VM — they default to empty and any test that requires a VM skips cleanly without one. `--vm` CLI help and `deploy_to_vm` docstring now reference the `VM_HOST` env var instead of a specific hostname. `pytest.ini` integration marker description updated to match
- **`vm-test-manifest.json` is placeholder-driven**: `default_vm`, `test_environments[0]`, and `qa_vm` blocks now carry `<test-vm-name>` / `<test-vm-ip>` / `<qa-vm-name>` / `<qa-vm-ip>` / `<qa-vm-baseline-snapshot>` placeholders with a new `_example_note` key in each block explaining the replacement pattern. `python_version` requirement loosened from `3.14` to `3.11+` to match realistic installer expectations
- **QA test modules parameterized (`test-audiobook-manager-qa-app.md`, `test-audiobook-manager-qa-docker.md`, `test-audiobook-manager-qa-all.md`)**: VM host, VM name, SSH user/key, snapshot name, Docker container/image/mount paths all read from `vm-test-manifest.json` via `jq` at runtime — no hardcoded maintainer values. SSH credentials sourced from `QA_SSH_KEY` / `QA_SSH_USER` env vars

### Fixed

- **Personal IP/hostname/path scrub across the tree**: removed the maintainer's personal storage paths (e.g. the maintainer's array mount points), libvirt VM IPs (the three VM addresses), and VM hostnames (the three VM names) from tracked files. Live code now uses `${AUDIOBOOKS_DATA}` / `${AUDIOBOOKS_LIBRARY}` / `${AUDIOBOOKS_SOURCES}` indirection (including `install-manifest.json` path entries and the "Library directory readable" health check) and documentation uses placeholders like `<project-dir>`, `<test-vm-ip>`, `<qa-vm-name>`. Historical CHANGELOG entries, audit reports, and superpowers plans were genericized without losing descriptive intent
- **`upgrade.sh` copies `docs/reference-system.yml` to the install root**: parallel to the existing `VERSION` copy, so `/api/system/reference-system` works after an upgrade without requiring a fresh install or manual file placement
- **Auth blueprint split into six focused submodules**: `library/backend/api_modular/auth.py` (was ~4800 lines, Radon MI sprawling B) now delegates to `auth_admin.py`, `auth_account.py`, `auth_email.py`, `auth_recovery.py`, `auth_registration.py`, and `auth_webauthn.py`. All submodules read the module-level `_auth_db` via `LOAD_GLOBAL` at call time so monkeypatching `backend.api_modular.auth._auth_db` in tests works across every extracted route. `auth.py` is now 1351 lines with a clean Radon MI A (25.45). No behavior change — the blueprint, routes, decorators, and exports are identical
- **`translated_audio.py` Bandit B110 silent-exception fixes** (`library/backend/api_modular/translated_audio.py:331,646`): two `ffprobe` duration probes used `except: pass`, which swallowed genuine failures silently. Both sites now log at debug level (`logger.debug("ffprobe duration probe failed (non-fatal): %s", e)`) so the fallback path remains intentional but is observable in logs. Dropped Bandit findings 62 → 60
- **Shell script indentation re-normalized to project config** (50+ `.sh` files): a prior `shfmt -i 2` run violated `.editorconfig`'s `indent_size = 4` for `*.sh`. Re-ran `shfmt -i 4 -ci -sr -w` across every modified shell script (`upgrade.sh`, `install.sh`, `uninstall.sh`, all `config-migrations/*.sh`, `data-migrations/*.sh`, `scripts/*.sh`, `library/scripts/**/*.sh`, `dev/*.sh`, `docker-entrypoint.sh`, `launch.sh`, `migrate-api.sh`, `create-release.sh`, `library/setup.sh`, `library/launch*.sh`, `library/scanner/*.sh`). All scripts pass `bash -n` and `shellcheck -S warning`. Diff shrank 6122 → 1058 lines (legitimate canonicalization only)
- **`pypinyin` install + test monkeypatch clarification**: `pypinyin>=0.55.0` is pinned in `library/requirements.txt:27` but was absent from the maintainer's dev host. Four tests failed with `ModuleNotFoundError: pypinyin` (`test_translations_api`, `test_translations_helpers_coverage` x2, `test_utilities_ops_audible_extended`). Install + `library/tests/test_multi_session.py` monkeypatch clarification (point `"backend.api_modular.auth._auth_db"` at the module-level variable, not a submodule attribute) bring the suite back to 4513 passed / 0 failed
- **`logging` import dedup in `library/backend/api_modular/__init__.py`**: removed redundant inner `import logging` inside the exception handler (already imported at line 19)
- **Round 10 type/naming residuals**: `library/backend/migrations/migrate_to_normalized_authors.py` — renamed shadowed `db_path` to `cli_db_path` in the CLI entry point so it no longer collides with the module-level constant. `library/scripts/enrichment/__init__.py` — added `from typing import Any` and typed the accumulator as `dict[str, Any]`, plus `assert row_id is not None` for the optional branch. `library/scripts/enrichment/provider_local.py` — prefixed the unused `_book` arg and typed the result accumulator as `dict[str, str | float]`. `library/scripts/{find_duplicates,generate_hashes,populate_genres,google_play_processor,update_metadata_from_source}.py` — prefixed unused args with `_` to satisfy ruff ARG rules without changing signatures
- **`library/requirements-dev.txt`**: pinned `astroid>=4.0.4,<4.1` so pylint's AST parser stays on the tested minor across dev hosts

## [8.3.0.1] - 2026-04-16

### Fixed

- **Asset cache-busting timestamps updated**: stale `?v=` timestamps on CSS/JS/iframe references in `shell.html` and `index.html` caused Chromium's disk cache to serve old flex-layout stylesheets after the v8.3.0 deploy, resulting in a blank library grid that didn't resize on desktop browsers. Updated all cache-buster timestamps to force fresh asset loads
- **CodeQL security fixes in streaming translation API**: added input validation to all 6 route handlers in `streaming_translate.py` — `_sanitize_locale()` rejects path traversal and log injection via strict regex (`^[a-zA-Z]{2}(?:-[a-zA-Z0-9]{1,8})?$`), and `audiobook_id`/`chapter_index`/`segment_index` are coerced to `int` at route boundaries. Resolves 6 `py/log-injection` and 2 `py/path-injection` CodeQL alerts

## [8.3.0] - 2026-04-16

### Added

- **Streaming translation pipeline**: on-demand, real-time translation triggered by playback — when a user presses play on an untranslated audiobook, the system dispatches chapter-level work to GPU workers (Vast.ai/RunPod), buffers 3 minutes of translated audio, then begins playback. Pre-translated books (batch pipeline) serve instantly from cache
  - New state machine: IDLE → BUFFERING (overlay + audio notification) → STREAMING (playing with pipeline ahead)
  - WebSocket push events: `segment_ready`, `chapter_ready`, `buffer_progress` for real-time player updates
  - Segment bitmap tracking — player knows instantly which 30-second segments are cached for seamless seek vs re-buffer decisions
  - Seek/skip handling: ±30s within buffer = seamless; beyond buffer = re-enter buffering with overlay + notification
  - GPU warm-up on app open for non-English locales to reduce cold-start latency
  - Consolidation: streaming segments merge into permanent `chapter_subtitles` entries so future plays are free
- **Streaming coordinator API** (`library/backend/api_modular/streaming_translate.py`): `POST /api/translate/stream`, `GET /api/translate/segments/<id>/<ch>/<locale>`, `GET /api/translate/session/<id>/<locale>`, `POST /api/translate/warmup`, `POST /api/translate/seek`, `POST /api/translate/segment-complete`, `POST /api/translate/chapter-complete`
- **Streaming worker script** (`scripts/stream-translate-worker.py`): chapter-level GPU worker that polls `streaming_segments` for pending work, splits chapter audio into 30-second segments, processes each through STT → Translation → VTT, and reports completion via HTTP callbacks
- **Buffering overlay UI**: visual progress bar with spinner, animated slide-up above the player bar, gold-themed to match the existing design — shows segment count progress (e.g., "3 / 6")
- **Localized buffering notification audio**: pre-generated edge-tts audio clips played during buffering state — `zh-Hans` (XiaoxiaoNeural) and `en` (AriaNeural) fallback
- **Database migration 004**: `streaming_segments` table (per-segment state tracking with priority, worker assignment, inline VTT content) and `streaming_sessions` table (active session tracking with GPU warm-up signal)

## [8.2.3.6] - 2026-04-15

### Fixed

- **`localization/fallback.py` now retries the remote provider before falling
  back to local**: a single transient `requests.exceptions.RequestException` /
  `OSError` / `TimeoutError` from a RunPod HTTPS proxy used to trigger an
  immediate permanent CPU fallback, dropping that worker's throughput to
  ~1/40th of GPU for the rest of the chapter. `with_local_fallback()` now
  retries up to `REMOTE_MAX_ATTEMPTS=4` times with `(2s, 5s, 15s)` exponential
  backoff and only falls back to local after all retries fail. Local-provider
  failures are still not retried — real errors propagate. Observed impact:
  prevents silent throughput collapse across the 6×L40S fleet during RunPod
  proxy hiccups, which were the primary cause of the 2026-04-14 stalled
  backlog. Covered by `library/tests/test_stt_runtime_fallback.py`
- **`scripts/audiobook-translations` `+` / `-` key handling in the queue
  manager TUI**: tty was not in cbreak mode, so single-key concurrency
  adjustments required pressing Enter. Now reads one char at a time

## [8.2.3.5] - 2026-04-15

### Added

- **Multi-book-per-GPU concurrency**: new `WORKERS_PER_GPU` env var
  (default 4) spawns N parallel `batch-translate.py` workers per Vast.ai/RunPod
  tunnel. All N share a single `faster-whisper` model instance on the GPU (no
  extra VRAM) — the remote gunicorn now runs `-k gthread --threads N`, and
  CUDA releases the GIL so N transcribes run truly concurrently. On L40S
  (48GB) this cuts per-book wall time ~4× and collapses the ~1665-book
  backlog from ~70 hrs / $225 to ~18 hrs / $60 on the same 6-GPU fleet.
  Configurable via `/etc/audiobooks/scripts/translation-env.sh`; set to 1 to
  restore pre-change single-stream behavior

### Changed

- **Atomic job claim in `batch-translate.py::next_pending_job`**: replaced the
  SELECT-then-UPDATE pair (race window where two workers could claim the same
  `translation_queue` row) with a single `UPDATE ... RETURNING` statement.
  Required for correctness under `WORKERS_PER_GPU > 1`; harmless with 1.
  Requires SQLite ≥ 3.35 (shipped 2021-03; Arch/CachyOS 3.51, Debian 13 3.46
  — all supported targets satisfy it)

## [8.2.3.4] - 2026-04-15

### Security

- **`project_root` info-leak avoided**: The 8.2.3.3 attempt populated
  `project_root` directly on the unauthenticated `/api/system/version` endpoint,
  which previously had project_root removed on purpose (filesystem-path
  disclosure to anonymous callers). Reverted that change and added a new
  admin-gated `/api/system/install-info` endpoint (`@admin_or_localhost`) that
  returns only the install path. `utilities.js::loadVersionInfo()` now calls
  both endpoints — anonymous callers see version only, admins see the install
  path

### Fixed

- **Upgrade modal truncated tweak version**: `scripts/upgrade-helper-process` version regex (`[0-9]+\.[0-9]+\.[0-9]+`) dropped the optional 4th segment, so the modal showed `8.2.3 → 8.2.3` instead of `8.2.3 → 8.2.3.2`. Extended both `current_version` (line 342) and `available_version` (line 345) parsers with `(\.[0-9]+)?` to preserve `x.y.z.w`. `new_version`/`old_version` parsers at lines 551–552 already had the fix
- **APPLICATION VERSION panel — INSTALL PATH "-"**: the utilities page was reading `data.project_root` from the public version endpoint, where it wasn't (and shouldn't be) populated. Moved to the new `/api/system/install-info` admin endpoint
- **Stale JS cache-buster on `utilities.html`**: `utilities.js?v=1775585227` was not bumped when the new `loadVersionInfo()` two-call pattern shipped, so browsers with the utilities page cached kept running the old JS and INSTALL PATH stayed "-" even after upgrade. Bumped to `?v=1776270600` so clients re-fetch on next page load

## [8.2.3.3] - 2026-04-15 [WITHDRAWN]

Release withdrawn — CI failed on `test_utilities_system.py::TestGetVersion::test_returns_version_from_file`. The 8.2.3.3 attempt added `project_root` to the unauthenticated `/api/system/version` response, which violated the pre-existing security contract (no filesystem-path disclosure to anonymous callers). See 8.2.3.4 for the corrected fix.

## [8.2.3.2] - 2026-04-15

Re-release of 8.2.3.1 — the v8.2.3.1 GitHub release was created immutable with no
tarball asset and could not accept uploads, blocking the upgrade path. Content is
identical to the intended 8.2.3.1 release.

## [8.2.3.1] - 2026-04-15

### Added

- **`docs/GPU-FLEET-OPS.md`**: end-to-end reference for renting, bootstrapping,
  monitoring, and tearing down the Vast.ai + RunPod Whisper STT fleet used by
  the translation pipeline. Covers SSH tunnel setup, `translation-env.sh`
  configuration, `audiobook-translate` / `audiobook-fleet-watchdog` timers,
  and `teardown-gpu.sh` usage. Cost model and troubleshooting included

### Changed

- **Dependency bumps (minor)**: `gevent` 25.9.1 → 26.4.0, `filelock` 3.25.2 →
  3.28.0 (CVE floor updated), `marshmallow` 4.2.4 → 4.3.0, `pytest` 9.0.2 →
  9.0.3 (dev), `mypy` 1.20.0 → 1.20.1 (dev), plus transitives. `requirements.txt`
  and `requirements-docker.txt` floors raised accordingly
- **Complexity reduction — 10 D/E/F functions refactored to A-grade**: extracted
  cohesive blocks (validation, API calls, mapping, persistence, state transitions)
  into private `_`-prefixed helpers. Public signatures, return shapes, log
  messages, exceptions, and side-effects are bit-identical. Affects
  `library/backend/api_modular/translations.py` (`batch_translate` F/50 → A/2,
  `on_demand_translate` E/33 → A/2, `_translate_missing` D/28 → A/2,
  `translate_strings` D/21 → A/3), `library/scripts/enrichment/` (`AudibleProvider.enrich`
  E/31 → A/3, `GoogleBooksProvider.enrich` D/21 → A/3, `enrich_book` D/28 → A/4),
  `library/localization/transfer.py` (`import_translations` E/31 → A/5,
  `export_translations` D/25 → A/1), and `library/localization/translation/deepl_translate.py`
  (`DeepLTranslator.translate` D/22 → A/5). `radon cc library/ -nc -e 'library/tests/*'`
  now reports zero D/E/F grades

## [8.2.3] - 2026-04-14

### Added

- **Systemd hardening across remaining units**: `audiobook-fleet-watchdog.service`,
  `audiobook-translate.service`, `audiobook-translate-check.service`, and
  `audiobook-shutdown-saver.service` now set `NoNewPrivileges=yes`,
  `ProtectSystem=full`, and `ProtectHome=read-only`. `PrivateTmp=yes` added
  everywhere except `audiobook-shutdown-saver.service` (intentionally omitted —
  needs real `/tmp` to flush staging files before shutdown)

### Changed

- **`upgrade.sh` normalizes ownership + permissions on every run**: the
  `verify_installation_permissions()` helper now unconditionally resets
  `audiobooks:audiobooks` ownership and canonical mode bits across the entire
  install tree, venv `bin/` entries, TLS key (`0640`), `auth.key` (`0600`), and
  `auth.db` (`0640`). Prevents recurrences of the 2026-04-14 outage where
  `/opt/audiobooks` was left `<deploy-user>:<deploy-user>` `0700` after an interactive rebuild
  and blocked the service account from reading its own install. Paths are
  resolved via `${AUDIOBOOKS_CERTS}` / `${AUDIOBOOKS_VAR_DIR}` from
  `lib/audiobook-config.sh` (no hardcoded paths)

### Fixed

- **Permission normalizer now chmods extension-less shebang wrappers**:
  the first pass of the unconditional normalizer only handled `*.sh` and
  `launch*.sh`, which silently reset `/opt/audiobooks/scripts/audiobook-*`
  (extension-less entry points) to `0644`. The `/usr/local/bin/audiobook-*`
  symlinks then failed the `-x` test and `reconcile-filesystem.sh` reported
  20 "missing wrapper" drift items on every upgrade. The normalizer now
  detects `#!` shebang headers under `$target/scripts` and chmods those files
  to `0755`. Fix applied in `lib/audiobook-config.sh`, `install.sh`, and
  `upgrade.sh`. Verified on the test VM: drift count dropped
  from 20 to 0 after re-deploy
- **markdownlint cleanup**: `CHANGELOG.md`, `README.md`, and
  `docs/MULTI-LANGUAGE-SETUP.md` now pass `markdownlint-cli2` with zero errors.
  Wrapped long CHANGELOG bullets, added blank lines around fenced code blocks
  and lists, tagged bare fences with `text` language
- **`docs/ARCHITECTURE.md` line-length fix**: the localization-subsystem
  intro paragraph on line 710 was 681 chars; wrapped to ≤100 cols so
  `markdownlint-cli2 MD013` passes clean
- **Bandit B608 suppression moved to the reported line**: in
  `library/backend/import_to_db.py::get_enriched_books_in_library`, the
  `# nosec B608` comment was on the `cursor.execute(` line, but bandit
  reports the offense at the f-string that follows. The suppression now
  sits on the closing `"""` line where bandit actually flags it, bringing
  bandit MEDIUM count from 1 to 0
- **Release workflow no longer fails on immutable-release update**: the
  `v8.2.2.1` Release run failed because `softprops/action-gh-release`
  attempts to patch `target_commitish` on a release that `/git-release
  --promote` already created, and GitHub rejects that on immutable
  releases (`target_commitish cannot be changed when release is
  immutable`). Replaced the action with a `gh` CLI block that detects
  whether the release exists — uploads assets with `--clobber` if so,
  otherwise creates the release with `--generate-notes`. Works identically
  for tag-pushed-then-promoted and direct tag-push flows
- **Auth integration test timeouts raised to 45s**: `TIMEOUT = 15` in
  `library/tests/test_auth_integration.py` and `timeout=10` in
  `test_player_navigation_persistence.py::_get_auth_session` were below
  the ~20s SQLCipher-backed `/auth/login` response time observed on the
  test VM under load, causing 3 lifecycle tests to error as `ReadTimeout`
  and 5 Playwright tests to error at the auth setup step. Raised both to
  `45` — restores 3871-test baseline, Playwright tests skip cleanly
  instead of erroring when browser isn't available on the host
- **CI coverage config split**: new `.coveragerc.ci` omits the
  localization subsystem's GPU and external-service modules (Whisper
  STT, DeepL, Douban metadata, translation API routes) that cannot run
  in GitHub CI without live GPU/credentials. Strict `.coveragerc`
  remains the default for local/dev runs where external GPU resources
  (RunPod/Vast.ai) are reachable. `.github/workflows/ci.yml` now passes
  `--cov-config=../.coveragerc.ci` so CI sees 88.87% coverage instead
  of 82.88% with the localization subsystem included
- **Version drift in release artifacts**: `Dockerfile` `ARG
  APP_VERSION` was still `8.0.4` and `install-manifest.json`'s
  `"version"` was `8.0.4.1` — two and three minor versions behind the
  canonical `VERSION` file. Bumped both to `8.2.3` so the Docker
  image's `LABEL version` and the install manifest agree with every
  other version reference. Single-source-of-truth rule: packaging
  artifacts must move in lockstep with `VERSION`
- **AI self-promotion removed from user-facing docs**: the "AI
  development partner" / "Claude Code" attributions in
  `library/README.md` and `docs/MULTI-LANGUAGE-SETUP.md` were
  release blockers per the project's AI self-promotion prohibition
  (`.claude/rules/testing.md`). Removed both entries

## [8.2.2.1] - 2026-04-14

### Added

- **`audiobook-translations report`**: on-demand historical report of all
  completed translations, runnable anytime against the live DB. Unlike
  `status` (live daemon dashboard), `report` is an audit — "what has the
  pipeline actually delivered to date?" — useful for release notes, cost
  attribution, and verifying a locale rollout finished. Shows per-book
  locale, chapter count (from `chapter_subtitles`), wall-clock duration
  (`finished_at − started_at`), and finish timestamp, with a totals line.
  Options: `--locale LOCALE` to filter, `--since DATE` to window by finish
  date, `--csv` for spreadsheet export, `--no-summary` to suppress totals

## [8.2.2] - 2026-04-14

### Added

- **Three-layer cost-safety watchdog architecture** to prevent paying for
  idle GPU compute when the translation pipeline hangs. Prior behavior: a
  wedged daemon or dead remote fleet could silently burn hours of rented
  GPU time while `systemctl is-active` reported "running". Each layer
  catches a distinct failure mode:
  - **Layer 1 — daemon heartbeat** (`library/localization/queue.py`,
    `scripts/batch-translate.py`, `scripts/translation-check.sh`): new
    `translation_queue.last_progress_at` column bumped at pickup,
    per-chapter `_on_progress`, step transitions, and finish.
    `translation-check.sh` treats any `processing` row whose heartbeat is
    older than 15 minutes as wedged — restarts `audiobook-translate.service`
    and resets the row to `pending` so a fresh worker re-picks it
  - **Layer 2 — fleet utilization** (`scripts/fleet-watchdog.sh`,
    `systemd/audiobook-fleet-watchdog.service/.timer`): new oneshot running
    every 5 minutes. When the daemon is active AND `translation_queue` has
    `processing` rows AND zero new `chapter_subtitles` rows have been
    inserted in 20 minutes, the fleet is dead — restart the daemon to
    trigger re-provisioning and flip stuck rows back to `pending`. Catches
    the case where Layer 1's heartbeat is fresh (daemon is happily retrying)
    but the remote GPU instances died
  - **Layer 3 — remote dead-man TTL** (`scripts/translation-daemon.sh`
    whisper-server heredoc): embedded daemon thread in the Flask whisper
    server calls `shutdown -h now` after `IDLE_SHUTDOWN_SEC` (default 1800s)
    without a request. Each Vast.ai/RunPod instance halts itself if the
    local daemon stops talking to it, so a local crash can't leave remote
    GPUs burning
- **Per-book progress display in `audiobook-translations status`**: replaces
  the uninformative "5h12m ELAPSED" column with `X/Y (NN%)` showing chapter
  progress against the real total, plus a new `IDLE` column (seconds since
  last heartbeat) that colors yellow at ≥15min and red at ≥1h. Total
  chapter count persists on `translation_queue.total_chapters` via the same
  heartbeat path, so the denominator survives worker restarts
- **Data migration `003_translation_heartbeat.sh`** (MIN_VERSION=8.2.2):
  idempotent `ALTER TABLE` adding `last_progress_at` and `total_chapters`
  to existing queue rows, backfills `last_progress_at` from
  `started_at`/`created_at`, creates `idx_tq_last_progress`. Also applied
  in-place at daemon startup via `PRAGMA table_info` guard so upgrade paths
  that skip migrations still converge

### Changed

- **`install.sh` now explicitly enables `audiobook-translate-check.timer` and `audiobook-fleet-watchdog.timer`** instead of relying on `audiobook.target` auto-wanting. Matches the other timer-enable pattern in the installer and ensures watchdog coverage is active from first boot

## [8.2.1.1] - 2026-04-14

### Added

- **Interactive `--watch` controls in `audiobook-translations`**: live
  refresh now supports `+`/`-` to tune the tick interval (±5s, min 1s), `a`
  to toggle aggressive mode (fires the liveness check every tick instead of
  only when the daemon is idle), `r` to refresh immediately, and `q` to
  quit. Status output shows the current tick number, observed gap since the
  previous tick, active mode label, and an annotation on the `Timer:` line
  that explains how `--watch` is relating to the 5-minute systemd cadence
  (override, will-trigger-if-idle, or read-only)
- **`audiobook-translations check` subcommand**: one-shot invocation of `audiobook-translate-check.service` so operators can force the daemon-liveness check from the CLI without waiting for the 5-minute timer

### Changed

- **`translation-daemon.sh` health-check loop is now parallelized**: reorganized the per-instance recovery path into three phases — serial tunnel restart, parallel whisper-server probe and model-load, serial worker restart — so eight Vast.ai instances needing attention collapse from ~144s of back-to-back work into ~18s. Parent-process PID-map mutations stay in the serial phases so backgrounded subshells never race the parent's bookkeeping

### Fixed

- **ffmpeg chapter-split timeout now scales with chunk duration** (`library/localization/chapters.py`): the fixed 60s cap would kill stream-copy on large opus files with sparse sync points (e.g., a 10-hour chunk from a 266-hour Dostoyevsky collection). Timeout is now `max(120s, 60s + 5% × chunk_seconds)` — long chunks get room to finish, short chapters still bounded at 120s
- **Malformed UTF-8 bytes no longer crash TTS and glossary reads** (`library/localization/queue.py`, `library/localization/translation/glossary.py`): a single bad byte in an STT-provider-written VTT transcript or glossary file used to raise `UnicodeDecodeError` and fail the whole translation job. Both reads now use `errors="replace"` so isolated bad bytes become `U+FFFD` and downstream TTS skips them harmlessly

## [8.2.1] - 2026-04-13

### Added

- **Massively parallel translation pipeline** (`scripts/translation-daemon.sh`, `scripts/batch-translate.py`, `scripts/verify-translations.py`): Multi-GPU translation engine supporting simultaneous Vast.ai and RunPod instances with automatic GPU lifecycle management (provision → translate → teardown). Includes batch metadata translation, verification with quality scoring, and email reporting — all orchestrated through three new systemd units (`audiobook-translate.service`, `audiobook-translate-check.service/.timer`)
- **Translation queue CLI** (`scripts/audiobook-translations`): Extended with `status`, `pause`, `resume`, `start`, `stop` subcommands for operational control. Pause/resume uses DB state transitions (`pending` ↔ `paused`) so workers drain naturally when no pending jobs remain
- **Site-local translation configuration** (`etc/translation-env.sh.example`): GPU instance definitions (Vast.ai/RunPod IDs, SSH ports, API keys) now live in `/etc/audiobooks/scripts/translation-env.sh` — a site-local config file that survives upgrades. Ships with documented example template
- **GPU teardown and health-check scripts** (`scripts/teardown-gpu.sh`, `scripts/translation-check.sh`): Automated GPU instance lifecycle management and translation progress monitoring with email notifications

### Changed

- **Translation daemon reads site-local config**: `scripts/translation-daemon.sh` now sources `/etc/audiobooks/scripts/translation-env.sh` instead of embedding hardcoded GPU instance definitions, making the pipeline upgrade-safe

### Fixed

- **Hardcoded `/opt/audiobooks` path** in `scripts/audiobook-translations` help output: Replaced with `${AUDIOBOOKS_HOME}` config variable — was flagged by the no-hardcoded-paths test and CI
- **Email template tests depended on ephemeral patch file** (`library/tests/test_email_templates.py`): Tests loaded i18n keys from `/tmp/i18n_patch_v81_email.json`, a development-time shim that doesn't exist in CI. Removed the patch-file fixture since all email translation keys now live in the real locale catalogs (`library/locales/{en,zh-Hans}.json`)
- **CodeQL false positive dismissed** (alert #447, `py/sql-injection` in `audiobooks.py:599`): SQL query construction uses `_SORT_MAPPINGS` allowlist dict and `_FILTER_SPECS` hardcoded list — all user input goes through parameterized `?` placeholders
- **Conftest `i18n` module resolution**: Added `library/backend/` to `sys.path` in `tests/conftest.py` so the new `backend/api_modular/i18n_routes.py` can resolve `from i18n import ...` during test collection

### Security

- **Closed all semgrep ERROR and bandit MEDIUM+ findings**: Annotated 54 semgrep raw-SQL / tainted-SQL findings across 21 production files and 59 bandit MEDIUM findings in 14 test files with inline `# nosec B608` and `# nosemgrep:` suppressions plus rationale. Column/table names in DDL come from hardcoded allowlists; values use parameterized `?` placeholders
- **XSS hardening in `library/web-v2/js/{utilities,library}.js`**: Refactored 2 UNSAFE attribute-injection sinks to `document.createElement` / `textContent`; 4 UNSAFE-LITE template interpolations now escape format/duration/quality via existing `escapeHtml()` helper
- **Added `library/requirements-dev.txt`**: Pinned test and security tooling (pytest, ruff, mypy, bandit, pip-audit, playwright) for consistent dev environments across contributors

## [8.2.0.2] - 2026-04-13

### Fixed

- **Schema drift in auth database**: `preferred_locale` column was added to
  `schema.sql` (users and access_requests tables) but missing from
  `database.py` ALTER TABLE migrations, causing `SELECT *` queries to return
  columns in wrong positional order. Replaced all `SELECT *` in
  `UserRepository` and `AccessRequestRepository` with explicit column-list
  constants (`_USER_SELECT`, `_AR_SELECT`) that guarantee deterministic
  positional order regardless of physical table layout. Added missing ALTER
  TABLE migration for `preferred_locale` in users table
- **Schema version bump to 10**: Updated `SCHEMA_VERSION` constant and all test assertions to match `schema.sql` version 10 (was stuck at 9)
- **Missing `credentials: "include"` on i18n fetch calls** in `shell.js`: Two new fetch calls added by the localization feature (translated-audio lookup and translation bump) were missing auth cookie forwarding, which would fail silently when `AUTH_ENABLED=true`
- **Dry-run mode calling backfill script**: Data migration `001_podcast_detection.sh` attempted to execute `backfill_enrichment.py` even in `--dry-run` mode, triggering upgrade.sh's ERR trap when the script wasn't present in the target directory
- **CodeQL security alerts in i18n code**: Sanitized log injection vectors in `translations.py`, `search_cjk.py`, `i18n.py`, `i18n_routes.py`, and `whisper_gpu_service.py` — replaced user-controlled `str(e)` in error responses with generic messages, added regex validation for locale path construction, added `_sanitize_log()` helper for safe logging of user input
- **MIME-encoded email test assertions**: Updated 7 email tests to decode multipart/alternative MIME bodies (base64-encoded by i18n changes) before checking content
- **DeepL Pro quota handling** (`library/localization/translation/quota.py`): `QuotaTracker` was treating DeepL Pro's unlimited plan (`character_limit=0`) as falsy, leaving the default 500K cap in place and blocking translations for Pro users. Fixed by treating `0` as unlimited (sentinel: 1 trillion). Raised default `char_limit` from 500K to 1T for new installs
- **Batch translate endpoint now includes descriptions, series, and pinyin sort keys** (`library/backend/api_modular/translations.py`): Previously only translated titles and authors. Descriptions translated in sub-batches of 10 to stay within API limits. `db_path` passed to `DeepLTranslator` so translation memory (TM) cache is used
- **CVE-2026-39892 (cryptography)**: Bumped `cryptography` minimum from `>=46.0.6` to `>=46.0.7` in `requirements.txt` to resolve security advisory
- **Ruff format and additional CodeQL dismissals**: Applied `ruff format` across 55 files — `translated_audio.py`, `subtitles.py`, `email_templates.py`, `chapters.py`, `translations.py`, and test suite. Dismissed remaining CodeQL alerts for intentional patterns with documented rationale

## [8.2.0.1] - 2026-04-13

### Added

- **Multi-language setup and installation guide** (`docs/MULTI-LANGUAGE-SETUP.md`): Comprehensive documentation covering provider setup (DeepL, Vast.ai, RunPod, local GPU), configuration reference for all 16 environment variables, step-by-step guide for adding new languages, real-world cost and time investment breakdown (~$70k+ total project, ~$150-450 GPU costs for full library translation), translation asset portability, dependency matrix, attribution for all AI services, and troubleshooting guide
- **Admin exclusion rationale in all relevant docs**: Explained in README, ARCHITECTURE.md, About page, and Help page why the admin/backoffice UI is intentionally not translated — 100% of user-facing content is translated while admin-only tools used solely by the operator remain in English to avoid doubling maintenance for pages no patron ever sees

### Fixed

- **Untranslated tooltip title attributes** across all user-facing pages: Added `data-i18n-title` attributes to 102 interactive elements (buttons, links, inputs, selects) in `shell.html`, `index.html`, `help.html`, `about.html`, `claim.html`, `login.html`, and `register.html`. Added 63 new tooltip translation keys to both `en.json` and `zh-Hans.json` (1,039 keys total). The `i18n.js` engine already supported `[data-i18n-title]` selectors — the HTML elements were simply missing the attribute bindings
- **Unused import in localization pipeline** (`library/localization/pipeline.py`): Removed `Chapter` import that was flagged by ruff F401 and breaking CI

## [8.2.0] - 2026-04-13

### Added

- **Bilingual feature announcement banner** (`library/web-v2/js/feature-announce.js`, `css/feature-announce.css`): Art Deco styled one-time dismissible banner announcing Chinese language support — shows EN + ZH headlines, body text, and four feature highlight cards (Multi-Language, Subtitles, Transcript, CJK Search). Dismissed state persists in localStorage; safe DOM construction only (createElement + textContent)
- **Translation asset export/import CLI** (`scripts/audiobook-translations`): Portable transfer tool for moving subtitles, TTS audio, and metadata translations between environments without re-translating. Supports `export`, `import`, and `list` subcommands with configurable data directory
- **Localization documentation**: README updated with 8 localization feature bullets, ARCHITECTURE.md gains full "Localization & Translation Pipeline" section (STT → Translation → TTS architecture, provider tables, DB schema, CJK search/sort), help.html adds "Language & Translation" section with 4-card feature grid and 4 FAQ entries

### Fixed

- **Translation worker not starting on user-triggered locale bump** (`library/backend/api_modular/i18n_routes.py`): When a user changed their locale preference, the background translation worker was not spawned to process the new locale's pending translations

## [8.1.2] - 2026-04-12

### Added

- **Chapter-by-chapter subtitle generation** (`library/localization/chapters.py`): Audiobooks are now split into chapters via embedded ffprobe metadata (with Audible `chapters.json` sidecar fallback) and each chapter transcribed individually on the GPU, producing per-chapter VTT files with offset-adjusted timestamps. Replaces the prior whole-book-at-once architecture that blocked the GPU for 30–60+ minutes on long audiobooks
- **Chapter progress reporting**: Frontend subtitle generation banner now shows "Chapter 3 of 42: Title" with a teal progress bar during transcription. Status API returns `chapter_index`, `chapter_total`, and `chapter_title` fields for real-time polling. i18n keys added for en and zh-Hans
- **On-demand TTS generation banner** (`library/web-v2/css/i18n.css`): Styled banner for text-to-speech generation with spinner, progress text, phase labels, and error/done states — mirrors the subtitle generation banner design
- **TTS request endpoint and job tracking**: User-facing `/api/user/tts/request` endpoint with per-user cooldown, background thread generation, and status polling via `/api/tts/status/<book_id>/<locale>`
- **Local GPU Whisper service** (`library/localization/stt/whisper_gpu_service.py`): Self-hosted Whisper transcription service for ROCm AMD GPUs with 2 GB max content length
- **Data migrations framework** (`data-migrations/`): Version-gated data-state migrations that run during `upgrade.sh` when an upgrade crosses a declared version boundary. Each script declares a `MIN_VERSION` and is idempotent — safe to re-run but only triggered when the installed version is below the boundary. First migration: `001_podcast_detection.sh` (boundary v8.0.3)

### Changed

- **Gunicorn worker timeout**: Increased from 120s to 1800s with 60s graceful timeout — the prior value killed workers during GPU transcription of long audiobook chapters
- **Subtitle generation backend refactored**: Eliminated code duplication between admin and user endpoints by extracting shared `_start_generation()` function that handles background thread setup, chapter-by-chapter progress callbacks, and database writes

### Fixed

- **Gunicorn worker killed during GPU transcription** (prior session incident): `--timeout 120` caused SIGKILL of the worker process during long Whisper transcription requests, destroying the daemon thread that held the GPU connection. Manifested as a 400 error in GPU service logs (actually a broken pipe from the killed worker). Fixed by increasing timeout to 1800s
- **STT auto-selection preferred DeepL over Whisper**: Auto mode now correctly prefers Whisper for long-form audiobook work — DeepL's transcription endpoint rejects payloads above ~100 MB, and audiobooks routinely exceed that
- **STT provider priority favored unstable backends**: Auto mode now prefers Vast.ai (dedicated instance, reliable throughput) over RunPod (frequently resource-constrained) over local GPU (system instability risk under heavy Whisper loads). Previously local GPU was first, causing either system crashes or silent fallback to CPU transcription

## [8.1.1] - 2026-04-11

### Added

- **Installer architecture documentation**
  (`docs/INSTALLER-ARCHITECTURE.md`): Source-of-truth reference for
  `install.sh`, `uninstall.sh`, `upgrade.sh`, the manifest, and the
  reconciler — documents the 2026-04 drift incident, the canonical-defaults
  pairing rule (`library/config.py` + `lib/audiobook-config.sh` must agree),
  the subset-preservation invariant, and six rules for future installer
  changes
- **Content classification drift documentation**
  (`docs/CONTENT-CLASSIFICATION-DRIFT.md`): Explains how
  `audiobooks.content_type` gets stale when scans predate classification
  fixes, how to detect drift via cross-DB ASIN comparison, how to repair
  with a surgical ASIN-based rewrite, and why
  `library/scripts/backfill_enrichment.py --podcast-detection` must be run
  after any DB import on a Phase-0+ install. Documents the 2026-04-07 dev
  VM incident (scan preceded Phase 0 podcast detection commits `ccb863e` +
  `c10b335` by ~21 hours, leaving 101 rows mis-labeled as `Podcast` that
  should have been `Show`, `Episode`, or `Product`)
- **End-to-end uninstall preservation tests**
  (`library/tests/test_uninstall_keep_data.py`): Four pytest cases run
  `uninstall.sh --user --force` against a scratch `$HOME` and assert that
  `--keep-data` preserves DB, `auth.db`, `auth.key` (mode 0600 after
  restore), covers cache, and `audiobooks.conf`; `--delete-data` wipes
  them; preservation tolerates absent optional items; script stays
  executable
- **Manifest entry for flat-database drift**: `scripts/install-manifest.sh` `CONFIG_CANONICAL_DEFAULTS` now also lists `AUDIOBOOKS_DATABASE|${STATE_DIR}/audiobooks.db` so the reconciler strips the legacy flat-file override that pre-dated the `db/` subdirectory layout

### Changed

- **`config-migrations/002_strip_legacy_path_overrides.sh`** (renamed from
  `002_strip_legacy_covers_override.sh` via `git mv`): Now strips BOTH
  `AUDIOBOOKS_COVERS` (legacy `library/web-v2/covers` and `library/covers`)
  and `AUDIOBOOKS_DATABASE` (legacy `/var/lib/audiobooks/audiobooks.db`)
  via a shared `_strip_key` helper that only removes exact legacy defaults
  and preserves any user customization. `AUDIOBOOKS_VENV`/`AUDIOBOOKS_CERTS`
  deliberately excluded — their canonical defaults still live under
  `${AUDIOBOOKS_HOME}/library/*`
- **`etc/audiobooks.conf.example`** — all path keys commented out:
  `AUDIOBOOKS_DATA`, `LIBRARY`, `SOURCES`, `SUPPLEMENTS`, `HOME`,
  `DATABASE`, `COVERS`, `RUN_DIR`, `CERTS`, `LOGS`, `VENV`, `CONVERTER`,
  `AUTH_DATABASE`, `AUTH_KEY_FILE`, `DATA_DIR`. Added preamble explaining
  that hardcoding defaults in this template is the exact drift mechanism
  that caused the 2026-04 cover-art 404 / split-DB incident. Users
  uncomment only the keys they actually want to override

### Fixed

- **`uninstall.sh --keep-data` silently wiped user state** (2026-04
  incident): The helper preserved only
  `/srv/audiobooks/{Library,Sources,Supplements}` and happily deleted
  `/var/lib/audiobooks` (DB, `auth.db`, covers cache) plus
  `/etc/audiobooks/audiobooks.conf` and `auth.key`. New
  `stage_preserved_state` stages DB dir, `auth.db`, `auth.key`, covers
  cache, and `audiobooks.conf` to a `mktemp -d` with an `EXIT` trap;
  `restore_preserved_state` replays the staging dir after the wipe,
  re-applies `chmod 0600` to `auth.key`, and re-chowns everything to the
  service account. `--delete-data` short-circuits staging entirely
- **`install.sh --fresh-install` lost new config keys**: Because uninstall now restores `audiobooks.conf`, a fresh install path would keep the OLD config and never pick up new default keys. `do_fresh_install` Step 3b now deletes the restored `audiobooks.conf` so `install.sh` writes a fresh default, and Step 5 merges the user's non-default overrides back on top from `fresh_backup_dir`
- **`do_fresh_install` auth.db staging path**: Now uses canonical `${state_src}/auth.db` with a fallback to legacy `${state_src}/db/auth.db` for pre-v8 installs that still kept the auth DB under `db/`
- **`uninstall.sh` user-mode crash on /tmp/audiobook\* artifacts**: In user mode, `remove_runtime_files` would try to unlink `/tmp/audiobook-staging` owned by the `audiobooks` service account and crash on the sticky-bit. New `_can_touch_runtime` helper gates removal on ownership (`[[ -O "$target" ]]` — not `-w`, which lies on group-writable sticky-bit dirs) and skips anything the invoking user doesn't own, logging the skip instead of failing
- **Dev VM content classification drift** (2026-04-07 incident): The dev VM's
  audiobooks DB was bulk-imported on 2026-04-07 19:20:17 — all 1,844 rows
  landed in a one-second window, 21 hours before commits `ccb863e` and
  `c10b335` added Phase 0 podcast detection (publisher/author heuristics +
  backfill sweep). Because `content_type` is set at insertion time and never
  recomputed, dev rows stayed mis-labeled while prod's later scan correctly
  classified the same titles. Total **118 rows reclassified** in four passes:
  (1) 101-row ASIN-JOIN cross-sync from prod's TSV — 70 `Podcast`→`Show`,
  21 `Podcast`→`Episode`, 10 `Podcast`→`Product` false-positive corrections;
  (2) 1 Brian Cox `Meditation` singleton → `Product`; (3) 10 Wondery ad-free
  rows caught by `backfill_enrichment.py --podcast-detection` publisher
  heuristics (America's Coup in Iran, Encore: Enron, The Osage Murders);
  (4) 6 residual rows — 3 Michelle Obama "The Light Podcast" episodes and
  3 Stephen Fry "Ep." episodes — caught only by a secondary
  cross-classification author-match query after an initial "resolved" claim
  was disproven by the user's browser screenshots. The 6-row blind spot
  existed because the ASIN-JOIN requires prod and dev to share ASINs; these
  titles had different ASINs on prod, so the JOIN never linked them, and
  their authors weren't in `_PODCAST_PUBLISHERS`. Root-cause prevention (run
  `backfill_enrichment.py --podcast-detection` after any DB import on a
  Phase-0+ install) and the new cross-classification author-analysis
  detection pattern are now documented in
  `docs/CONTENT-CLASSIFICATION-DRIFT.md`. Final state verified via Playwright
  against the dev hostname: API `total_count: 1160`, zero Michelle
  Obama / Stephen Fry podcast episodes in the library view, matching the
  user's independent browser check

## [8.1.0] - 2026-04-11

### Added

- **Internationalization (i18n) — Simplified Chinese (zh-Hans)**: Full localization pipeline. Catalog-based UI strings (`library/locales/en.json`, `library/locales/zh-Hans.json`) cover the static chrome (header, navigation, player controls, modals, account screens, error messages). On-demand DeepL translation overlay handles dynamic and admin-authored content
- **On-demand DeepL translation cache** (`library/backend/api_modular/translations.py`): `/api/translations/strings` (POST hash-based lookup) and `/api/translations/by-locale/{locale}` (GET full snapshot) endpoints. Backend hashes source strings with short SHA-256 and caches per-locale translations in `string_translations`. Frontend `i18n.js` mirrors the hash so the JS and Python sides agree on cache keys
- **Cross-frame locale sync**: Locale changes propagate from `shell.html` into the embedded `iframe#content-frame` (and vice versa) via `postMessage`, plus a global `localeChanged` event so individual modules (marquee, tutorial, sidebar, modal, maintenance banner) can re-render without a full page reload
- **DeepL overlay coverage**: Book card titles, author names, narrator names, series names, sidebar collection names, marquee new-book titles, sort options, tour step titles + descriptions, help.html and about.html headings, book detail modal title/author/narrator, accessibility panel button labels, and admin-authored maintenance panel + notification banner content all flow through the DeepL pipeline
- **Speech-to-text (STT) provider abstraction** (`library/localization/stt/`): Pluggable Whisper backends — DeepL transcription (legacy), self-hosted Vast.ai Whisper server, and an `auto` mode that prefers Whisper over DeepL when both are configured. `VastaiWhisperSTT` accepts both `faster-whisper` (top-level `words[]`) and `whisper.cpp` (`segments[].words[]`) response shapes, plus string-typed timestamps and `text`/`word` field aliases
- **Text-to-speech (TTS) provider factory** (`library/localization/tts/factory.py`): Config-driven backend selection via `AUDIOBOOKS_TTS_PROVIDER`. Supported: `edge-tts` (CPU default), `xtts-runpod` (RunPod serverless GPU), `xtts-vastai` (self-hosted Vast.ai XTTS v2 server). New `VastaiXTTSProvider` mirrors the Vast.ai Whisper architecture
- **On-demand subtitle generation banner** (`library/web-v2/js/subtitle-banner.js`): When a translated subtitle track is requested but missing, the player shows a GPU-aware progress banner while the backend generates it (job status surfaced via `/api/localization/jobs/{id}`). Tracks both Whisper STT and DeepL translation phases independently
- **Translated audio (XTTS) endpoint** (`library/backend/api_modular/translated_audio.py`): Generates translated voice tracks via the configured TTS provider, transcodes WAV (XTTS) or MP3 (edge-tts) to Opus, and records the actual provider name in `chapter_translations_audio.tts_provider`
- **About page Localization & AI Services attribution** (`library/web-v2/about.html`): Acknowledges DeepL, OpenAI Whisper, Coqui XTTS, Hugging Face, Vast.ai, RunPod, FFmpeg, and other vendors used in the translation pipeline
- **TTS provider factory test coverage** (`library/tests/test_tts_factory.py`): 12 unit tests covering provider selection, credential validation, language stripping (`zh-Hans` → `zh`), `synthesize()` request shape, and error paths — no GPU required
- **Vast.ai Whisper response-shape test coverage** (`library/tests/test_vastai_whisper_response_shapes.py`): 6 unit tests locking in both `faster-whisper` and `whisper.cpp` parser branches plus four edge cases (string timestamps, empty word entries, `text`/`word` aliases, duration fallback)
- **STT runtime fallback** (`library/localization/pipeline.py::_transcribe_with_fallback`): Wraps the per-request `provider.transcribe()` call so any `requests.exceptions.RequestException`, `OSError`, or `TimeoutError` from a remote STT provider (Vast.ai, RunPod, DeepL) triggers a one-shot retry against in-process `LocalWhisperSTT` (faster-whisper). Local provider failures are not retried — the error is real. Covered by 6 new unit tests in `library/tests/test_stt_runtime_fallback.py`
- **Workload-aware STT/TTS selection** (`library/localization/selection.py`, `pipeline.py`, `tts/factory.py`): New `WorkloadHint` enum (`SHORT_CLIP`, `LONG_FORM`, `ANY`) lets callers express intent. Long-form audiobook work prefers RunPod serverless → Vast.ai → local; short interactive clips prefer local to avoid cold-start. Both STT and TTS share the same `with_local_fallback()` helper (`library/localization/fallback.py`) so network errors retry locally exactly once
- **TTS runtime fallback** (`library/localization/tts/factory.py::synthesize_with_fallback`): Mirrors the STT fallback shape — any network error from an XTTS backend retries once against `edge-tts` (always-available local fallback, no cold-start, no GPU)
- **End-to-end subtitle pipeline test** (`library/tests/test_subtitle_pipeline_e2e.py`): Stubs `STTProvider` and `DeepLTranslator` so `generate_subtitles()` runs the full STT → sentence segmentation → alignment → VTT chain in ~0.1s without loading Whisper. Five tests cover source-only, dual-language, target-equals-source, silent-audio error, and VTT format sanity
- **Localized guest email templates**
  (`library/backend/api_modular/email_templates.py`): Magic-link, approval,
  denial, reply, invitation, and activation emails now render from the
  JSON catalogs via a new `render_email(template_name, locale, **vars)`
  helper. Adds `preferred_locale` columns to `users` and `access_requests`
  (migration `library/auth/migrations/010_user_locale.sql`) so senders
  pick the recipient's language. HTML scaffold lives in Python, all copy
  lives in the catalog; HTML bodies escape user-supplied values via
  `str.format_map` with an `_EscapedMapping` wrapper. 18 tests in
  `library/tests/test_email_templates.py`
- **Pinyin-based Chinese sort order**
  (`library/backend/api_modular/search_cjk.py`, `audiobooks.py`,
  `grouped.py`): Adds `pinyin_sort` column to `audiobook_translations`
  (migration `021_audiobook_translations_pinyin_sort.sql` + idempotent
  `backfill_pinyin_sort.py`), populated via `pypinyin` on every
  translation write and on demand for existing rows. Title grids for
  `locale=zh*` sort via `LEFT JOIN audiobook_translations ON locale` and
  `ORDER BY COALESCE(NULLIF(pinyin_sort, ''), audiobooks.title)`, so
  untranslated rows fall back to the English title instead of floating
- **CJK bigram search** (`library/backend/api_modular/search_cjk.py`):
  Queries containing any CJK character swap FTS `MATCH` for LIKE-based
  bigram matching against `audiobooks.title`, `audiobooks.author`, and
  `audiobook_translations.title`. Works around SQLite `unicode61`
  tokenizer dropping CJK characters entirely. 18 tests in
  `library/tests/test_chinese_sort.py`
- **DeepL quota + glossary + translation memory**
  (`library/localization/translation/quota.py`, `glossary.py`,
  `deepl_translate.py`): `QuotaTracker` persists monthly character usage
  in a new `deepl_quota` table (migration `020_deepl_quota.sql`) with
  soft warning at 90% and hard stop at 99%. `GlossaryManager` pushes a
  YAML-driven en→zh glossary (`library/localization/glossary/en-zh.yaml`,
  16 domain terms) to DeepL's `/v2/glossaries` endpoint once per process
  and caches the glossary ID by content hash. `DeepLTranslator.translate()`
  now checks `string_translations` (SHA-256 cache keys) before hitting
  the API, bills only unique misses, and writes results back to the TM.
  Admin endpoint `GET /api/admin/localization/quota` returns the
  snapshot. 5 tests in `library/tests/test_deepl_quota.py`
- **Document chrome localization**: All 11 user-facing HTML pages (`shell`, `index`, `about`, `help`, `register`, `login`, `contact`, `claim`, `verify`, `401`, `403`) tagged with `data-page-title-key` on `<html>`, rewritten on `localeChanged` via a new `applyChrome()` helper in `i18n.js`. Titles follow a consistent em-dash + localized-brand convention (`关于 — 图书馆` / `About — The Library`)
- **JavaScript string sweep**: 45 new keys wrap hardcoded English in `account.js`, `library.js`, `shell.js`, `subtitles.js`, `utils.js`, and `webauthn.js` (alerts, confirms, thrown `Error` messages, player bar fallbacks, relative-time helpers, WebAuthn diagnostics). Admin-only JS (`utilities.js`, `suggestions-admin.js`, `maint-sched.js`) intentionally excluded per i18n scope rules

### Changed

- **STT auto-mode prefers Whisper over DeepL**: When `AUDIOBOOKS_STT_PROVIDER=auto` and both Whisper (Vast.ai/RunPod) and DeepL are configured, the pipeline now picks Whisper for higher accuracy. DeepL remains the fallback when Whisper is unavailable
- **Backoffice scope stripped from translation**: `data-i18n="shell.backOffice"` removed from `shell.html`, orphan key removed from `en.json` and `zh-Hans.json`. Admin pages (`admin.html`, `utilities.html`) have no `data-i18n` tags and remain English-only — admin/back-office UI is fully excluded from end-user locales
- **Cache busters** for `library/web-v2/js/*.js` and `css/*.css` bumped to force browser reload of i18n-aware modules
- **Live connection state labels** in the player relabeled for clarity
- **Mobile play/pause button** tap target enlarged to meet WCAG touch-size guidelines

### Fixed

- **whisper.cpp `verbose_json` response shape parser**: `VastaiWhisperSTT` was assuming `faster-whisper`'s top-level `words[]` and crashed on `whisper.cpp`'s `segments[].words[]` shape. Now walks both shapes and falls back to `text`/`word` field aliases
- **Subtitle banner absolute-import path** (`subtitle_banner.py`): Was using a project-relative import that failed under the installed app's `sys.path`
- **STT job status tracking**: Subtitle generation jobs now correctly transition through `pending → transcribing → translating → complete` instead of jumping straight to `complete`
- **a11y panel button labels** translated via i18n (previously hardcoded English)
- **i18n locale fetch over CDNs**: Switched from `fetch(...)` defaults to `cache: "no-store"` so Cloudflare doesn't serve a stale `en.json` to a `zh-Hans` user
- **Marquee on-demand translation fallthrough**: New-book marquee titles now fall through to the DeepL pipeline when no catalog entry exists, instead of showing the English title to a Chinese user
- **Marquee re-fetches translations on locale change**: Was caching the English titles for the lifetime of the page
- **Book detail modal title/author/narrator translation**: Modal opens via `library.showBookDetail(id)` from inside the iframe — `_overlayModalTranslation` now swaps in DeepL'd title + author from the per-locale snapshot
- **Sidebar collection name translation**: Series and curated collection labels now translate on-demand via DeepL
- **Sort/marquee/narrator endpoint**: Translation lookup moved from POST to GET so it can be served from a CDN cache when available
- **zh-Hans review issues**: Multiple corrections to the Simplified Chinese catalog after first-pass review
- **Hardcoded SSH keys, users, and credentials**: Removed from `install.sh`, `upgrade.sh`, and helper scripts. All credentials now read from `audiobooks.conf` or environment variables

### Security

- **No hardcoded credentials in scripts**: Audit + cleanup of `install.sh`, `upgrade.sh`, and helper scripts to ensure no SSH keys, usernames, or passwords are baked into the repository

## [8.0.4.1] - 2026-04-08

### Added

- **Narrator backfill mode**: `--narrator-backfill` flag for `backfill_enrichment.py` re-enriches books that have ASINs but still show "Unknown Narrator" — fills in real narrator data from the Audible API
- **Phase 0 podcast detection**: Backfill script now runs a pre-enrichment scan that reclassifies items whose author or publisher matches known podcast networks (Wondery, Gimlet, Parcast, etc.) from `content_type='Product'` to `'Podcast'` — catches items without ASINs that the enrichment pipeline cannot reach

### Fixed

- **JS console errors in iframe context**: `account.js` threw TypeError when loaded inside the iframe (index.html) because `my-account-btn` only exists in shell.html — added null guards to `showAuthenticatedState`, `showSignInState`, and the DOMContentLoaded handler
- **WebSocket heartbeat always reported idle**: `websocket.js` referenced `audio-player` but the actual element ID is `audio-element` — heartbeat now correctly reports streaming/paused/idle state
- **Narrator enrichment sort_name constraint**: `_apply_narrators()` was inserting into the `narrators` table without `sort_name`, violating the NOT NULL constraint — now uses `generate_sort_name()` from `name_parser`
- **Narrator junction table cleanup**: Enrichment now handles both "Unknown" and "Unknown Narrator" placeholder entries in `book_narrators` — replaces either variant when real narrator data arrives from Audible
- **SQL nosemgrep annotation in f-string**: Two `cursor.execute(f"""  # nosemgrep:` calls in `audiobooks.py` embedded the `#` comment inside the SQL string, causing `sqlite3.OperationalError: unrecognized token` on `/api/filters` — restructured to place annotations on the `cursor.execute(` line
- **Podcast episodes in main library**: Wondery podcast episodes with `content_type='Product'` and no ASIN were not caught by the enrichment pipeline's publisher detection — Phase 0 now handles this at backfill time

## [8.0.4] - 2026-04-08

### Added

- **Enrichment provider chain**: Tiered metadata enrichment pipeline with four providers — Local (ASIN/series from files), Audible API (series, ratings, categories, editorial reviews), Google Books (ISBN, description, language, publisher), and Open Library (fallback series, subjects). Each provider fills only empty fields, never overwrites existing data
- **Enrichment orchestrator** (`library/scripts/enrichment/__init__.py`): Merge-only-empty semantics, column name validation, side-table writes for `audible_categories` and `editorial_reviews`, backward-compatible result format
- **Backfill enrichment script** (`library/scripts/backfill_enrichment.py`): Two-phase operation — Phase 1 recovers ASINs from `.voucher` files, Phase 2 runs the provider chain on all un-enriched books. CLI supports `--dry-run`, `--limit`, `--asin-only`
- **ASIN extraction from voucher files**: `extract_asin()` in `scanner/metadata_utils.py` now checks three sources in order: `chapters.json`, `.voucher` files in Sources directory, and source filenames
- **Systemd enrichment timer**: `audiobook-enrichment.timer` runs nightly at 3:00 AM with 10-minute random delay, `PartOf=audiobook.target`. The companion `audiobook-enrichment.service` runs the backfill script as a oneshot
- **`enrichment_source` column**: Tracks which provider enriched each book (local, audible, google_books, open_library)

### Fixed

- **Novel regex false positive**: Title pattern "X: A Novel" was extracting "A" as series name — fixed by requiring ≥2 characters in the series name capture group

## [8.0.3.2] - 2026-04-07

### Fixed

- **Mobile card checkbox placement**: Moved the hide/unhide checkbox from upper-left to upper-right on mobile book cards so tapping it selects the book without accidentally opening the detail view
- **Marquee title interaction**: New Books marquee titles are now clickable — tapping a title plays the book directly. Titles glow white on hover and the marquee pauses for easy selection
- **Project directory picker in upgrade UI**: The folder icon button implied a native file picker but only triggered an API scan against nonexistent allowlisted paths. Replaced with a "Scan" button, added `AUDIOBOOKS_PROJECT_DIR` config option, auto-populate and auto-scan when switching to project source, auto-select single results, and accept admin-typed paths directly
- **Path validation on project scan API**: Added null-byte check, `isabs()`, and `isdir()` validation for user-supplied `base_path` in `/api/system/projects` endpoint — resolved 3 CodeQL `py/path-injection` alerts
- **Shell script formatting**: Applied `shfmt` formatting to 12 shell scripts — standardized `case` statement indentation

### Changed

- **CI dependency bump**: Updated `docker/login-action` from 4.0.0 to 4.1.0 (Dependabot #30)
- **Security dependency upgrades**: Updated `requests` to 2.33.1 (CVE-2026-25645), `Pygments` to 2.20.0 (CVE-2026-4539), `pip` to 26.0 (CVE-2026-1703)

## [8.0.3.1] - 2026-04-03

### Changed

- **Error handling hardened across 11 API modules**: Replaced bare `except` clauses with specific exception types and logged tracebacks in `utilities_ops`, `utilities_system`, `library_ops`, `conversion_ops`, `enrichment_ops`, `maintenance_tasks`, `collection_ops`, `preference_ops`, `download_ops`, `auth`, and `admin`
- **Standardized module-level logging**: All API modules now use consistent `logger = logging.getLogger(__name__)` patterns
- **Updated 10 outdated pip dependencies**: Bumped `certifi`, `charset-normalizer`, `idna`, `Jinja2`, `MarkupSafe`, `packaging`, `pip`, `setuptools`, `urllib3`, `Werkzeug` to latest versions

### Security

- **Resolved 10 CodeQL security alerts**: Fixed log-injection vulnerabilities (unsanitized user input in log statements) and path-injection vulnerabilities (unsanitized path construction) across API modules
- **Bulk operation mode validation**: `mode` parameter in bulk operations now validated against an explicit allowlist to prevent injection

### Fixed

- **Documentation sync**: Updated README changelog section, ARCHITECTURE upgrade workflow documentation

## [8.0.3] - 2026-03-31

### Added

- **Logrotate configuration**: `config/logrotate-audiobooks` added to project and installed to `/etc/logrotate.d/audiobooks` by both `install.sh` and `upgrade.sh`; `uninstall.sh` removes it on teardown. Prevents `/var/log/audiobooks/` from growing unbounded.

### Fixed

- **Database path consistency**: `install.sh` was initializing the database at `/var/lib/audiobooks/audiobooks.db` instead of `/var/lib/audiobooks/db/audiobooks.db` (the canonical path used by all other components). Now creates the `db/` subdirectory and places the database there.
- **Systemd service cleanup**: Removed legacy `ExecStartPre` from `audiobook-api.service` that attempted to create `/opt/audiobooks/library/data/` at service start — this conflicted with `ProtectSystem=strict` which makes the filesystem read-only at runtime.
- **User preferences not applied on page load**: View mode (grid/list) and items per page were saved to the server but never loaded or applied when the library page loaded — only sort order was being restored. Added preference loading from both localStorage (instant) and server API (cross-device sync) for all browsing preferences
- **List view mode**: Added full list-view CSS layout — single-column grid with horizontal card layout (cover, title/author, actions), responsive mobile breakpoints
- **Items per page option mismatch**: Shell.html preferences modal offered 20/24/50/100 while the library page selector offered 25/50/100/200; unified to 25/50/100/200 across both locations
- **Default items_per_page**: Fixed backend and frontend defaults from "24" (not a valid option) to "50"
- **Accessibility settings not applied in iframe pages**: `a11y-consumer.css` was created with font-size, line-spacing, contrast, color temperature, and panel darkness rules, but was never linked in any iframe-loadable page (index, utilities, admin, help, about, contact). The shell's `accessibility.js` injected CSS custom properties into the iframe DOM on every load, but without the consuming stylesheet they had zero visual effect

## [8.0.2.2] - 2026-03-31

### Fixed

- **Mypy type errors resolved**: Fixed 47 type errors across 5 api_modular files — `get_db()` calls now use `Path` instead of `str`/`None`, added None guards for unconfigured database paths, removed implicit `None` returns from Flask route handlers
- **Dependabot auto-merge workflow**: Updated `dependabot/fetch-metadata` from invalid SHA (v2.4.0) to `v3.0.0` — workflow was failing on every Dependabot PR due to unresolvable action reference

## [8.0.2.1] - 2026-03-31

### Changed

- **Favicon updated to smile-book variant**: Replaced all 8 favicon/PWA assets (SVG, ICO, 16/32px PNG, apple-touch-icon, Android Chrome 192/512px) with upward-flipped book chevron ("smile") design. Updated Caddy maintenance page inline SVG data URI to match.

## [8.0.2] - 2026-03-31

### Fixed

- **Live Connections race condition**: Shell and iframe both opened competing WebSocket connections with the same session cookie.
  When the iframe's WS replaced the shell's in ConnectionManager, the shell's finally-block unregistered by session_id —
  nuking the iframe's connection too, resulting in "Live Connections: 0" even with active users. Server-side `unregister()`
  is now ownership-aware (only removes if WS object matches). Client-side iframe now receives events via `postMessage`
  bridge from the parent shell instead of opening a duplicate WebSocket.

## [8.0.1.5] - 2026-03-31

### Added

- **Favicon and PWA icons**: Custom headphones+book SVG favicon with full browser coverage — SVG, ICO, 16/32px PNG, apple-touch-icon (180px), Android Chrome icons (192/512px), and web app manifest for PWA home screen shortcuts. All 13 standalone HTML pages include favicon link tags. Caddy maintenance page uses inline data URI for self-contained favicon display.

## [8.0.1.4] - 2026-03-30

### Changed

- **Cyclomatic complexity refactoring**: Extracted nested Flask route handlers to module level across 14 `api_modular` files; decomposed complex functions into focused helpers. 1353 functions scanned — zero at C-grade or worse. All route handlers are now registered at module level with `@blueprint.route()` decorators; `init_*_routes()` functions are thin wrappers that set the module-level `_db_path` variable. No API changes.

### Fixed

- **Sort order persistence across sessions**: Sort selection now survives iframe navigation (back office, collections) and full page reloads; localStorage is the browser-local source of truth with server API as cross-device sync; profile modal sort dropdown aligned with main page values; all preference PATCHes use `keepalive` to complete even during page unload

## [8.0.1.3] - 2026-03-30

### Fixed

- **Proxy PATCH method**: Added missing `do_PATCH` handler to `proxy_server.py` — previously returned HTTP 501 for all PATCH requests (e.g., admin settings toggle)
- **Proxy PATCH body forwarding**: `_read_request_body` now includes PATCH alongside POST/PUT — previously dropped the JSON body, causing Flask to return HTTP 400
- **CORS PATCH support**: Added PATCH to `Access-Control-Allow-Methods` header in OPTIONS preflight responses

### Changed

- **Download timer interval**: Reduced from 6h to 5min; boot delay reduced from 30min to 2min for faster initial download checks
- **Edison bulb indicator**: Enlarged (28×49 → 40×70px), brighter glow colors, and pulsing scale animation for better visibility in Back Office header

### Fixed

- **Sort order persistence**: Sort preference now persists via localStorage (instant) and server API (cross-device); previously the async API call could race with page load or fail silently for guests; clear-search also syncs sort reset
- **Mobile horizontal overflow**: Changed `.letter-groups` `flex-wrap: nowrap` → `wrap` so letter-group buttons flow to multiple rows on narrow viewports instead of overflowing; added `overflow-x: hidden` on body; added 480px breakpoint for filter actions, compact letter buttons, pagination wrap, and vertically-stacked results info
- **Shellcheck fixes**: SC2162 (add `-r` to `read`), SC2181 (direct exit code check), SC2086 (quote variables), SC2317 (remove unreachable exit), SC2012 (replace `ls` with `find`), SC2001 (use parameter expansion), SC2029 (document intentional client-side expansion) across `launch.sh`, `setup.sh`, `start-dev.sh`, `config-migrations/001_add_run_dir.sh`, `create-release.sh`, `install.sh`, `upgrade.sh`
- **Back Office upgrade panel**: Removed hardcoded dev path placeholder from upgrade source field

## [8.0.1.2] - 2026-03-30

### Added

- **Multi-session login**: Admin-controllable toggle for concurrent device logins — global default setting plus per-user override (yes/no/default) in Back Office
- **Edison bulb indicator**: Animated Edison bulb in Back Office header lights up when there are unread user suggestions
- **Reading glasses icon**: Accessibility button in shell header uses reading glasses icon with label; all shell header buttons now have visible labels

### Changed

- **Shell header restructure**: Shell header reorganized per user feedback — navigation and controls reordered for improved usability
- **`index.html` redirect**: Direct access to `index.html` now redirects to shell wrapper; all shell navigation links target the iframe
- **Complexity refactoring**: Refactored 84 functions from C/D/E/F-grade cyclomatic complexity down to A/B-grade across 47 files — decomposed using helper extraction, table-driven dispatch, and guard clauses for improved maintainability, readability, and testability
- **Architecture documentation**: Added "Code Quality & Complexity Management" section to ARCHITECTURE.md documenting the complexity policy, refactoring patterns used, and enforcement via `/test` audits

### Fixed

- **Claim token hash mismatch**: Fixed PendingRegistration storing hash of full 32-char token while validate used hash of 16-char truncated token — passkey user creation → claim → login round trips now work correctly
- **Accessibility font size**: Font size setting now applies to `html` element (not `body`), ensuring changes propagate into iframe content
- **Accessibility iframe propagation**: Accessibility settings (font size, contrast, reduced motion) now visually affect iframe content via `a11y-consumer.css`
- **Shell navigation links**: Shell header links now correctly target the iframe instead of the top-level window
- **Sort preference persistence**: Sort preference now persists correctly in shell header; Help and Back Office buttons restored
- **Audit fixes**: SC2024 sudo redirect corrections, script permissions, markdown formatting, and Caddy config formatting
- **Bandit B608 cleanup**: Removed 12 stale `nosec B608` annotations from non-f-string lines; added proper suppression to 40 false-positive SQL f-strings using module constants
- **Converter service**: Added `LimitNOFILE=65536` to `audiobook-converter.service` matching API service configuration
- **Audit pass 2**: Reformatted 36 Python files with ruff; fixed 26 mypy type errors across 15 files (type annotations, Optional guards, urllib.parse.quote import); fixed 19 markdownlint issues in tracked rule and template files
- **Audit pass 3**: Fixed TOTP secret mismatch in `test_player_navigation_persistence.py` (5 test errors);
  sanitized control characters in log messages (`audiobooks.py`, CodeQL py/log-injection #380/#381);
  added content-type allowlist for cover image proxy responses (`proxy_server.py`, CodeQL py/http-response-splitting #382);
  fixed `/api/covers/default.jpg` → `/covers/default.jpg` in `utilities.js` (was always 404);
  replaced dead `author_name` parameter with `entity_label` in merge validation errors (`admin_authors.py`);
  ruff-formatted 5 files; fixed mypy errors in 4 test files
- **Playwright test resilience**: Playwright tests now skip gracefully when the VM library is empty (pristine VM), instead of erroring on missing test data

## [8.0.1.1] - 2026-03-30

### Fixed

- **Cover art loading failures**: Covers now served as static files directly from the proxy, bypassing the Flask proxy hop that caused ~5.5% of cover images to fail loading through the external stack (Cloudflare tunnel → Caddy → proxy → Flask urllib.request). Content-addressed filenames get immutable cache headers.
- **Cover onerror retry**: Cover image `onerror` handler now retries twice with staggered delays (500ms, 1s) before falling back to placeholder, instead of immediately destroying the `<img>` element

## [8.0.1] - 2026-03-29

### Changed

- **Backend consolidation**: Extracted shared `run_async_operation()` and `handle_result()` into `utilities_ops/_helpers.py`, eliminating ~490 lines of duplicated async endpoint boilerplate across library.py, hashing.py, audible.py, and maintenance.py
- **Scanner consolidation**: Created `scanner/utils/` package with shared `SUPPORTED_FORMATS`, `is_cover_art_file()`, and `get_or_create_lookup_id()` — previously duplicated across 4 scanner modules
- **Frontend consolidation**: Extracted shared API client (`js/api.js`) and utility functions (`js/utils.js`) for date formatting, operation polling, and auth checking — removed ~305 lines of duplicated frontend code
- **CSS variable consolidation**: Extracted repeated transition, shadow, and other values into CSS custom properties in theme-art-deco.css; replaced hardcoded values across 13 CSS files
- **Test helper consolidation**: Moved shared `wait_for_thread_completion()` into `tests/helpers/` package for reuse across utilities_ops test files

### Fixed

- **Python 3.14 compatibility**: Added `encodings.idna` import in conftest.py to fix werkzeug hostname resolution under Python 3.14

## [8.0.0] - 2026-03-28

### Added

- **Per-user preferences**: Key-value preference system with `user_preferences` table, full CRUD API (`/api/preferences`), and 19 unit tests — supports theme, layout, and display customization per user
- **Dynamic collections**: Auto-generated collections from enrichment data (genres, narrators, decades, ratings, etc.) with `/api/collections` endpoint and 36 unit tests — browsable curated groupings without manual curation
- **Accessibility quick panel**: Slide-out accessibility settings panel with font size, contrast, reduced motion, and dyslexia-friendly font controls — persists via user preferences API
- **Account preferences UI**: Account settings page for managing display preferences, notification settings, and accessibility options
- **Series metadata on library cards**: Series name and book order number displayed on library card overlays

### Fixed

- **Scanner-importer field mismatch**: `enrich_metadata()` now outputs `eras` (list) in addition to `literary_era` (string) — bulk importer (`import_to_db.py`) expected `eras` but scanner only produced `literary_era`, silently dropping era data for all bulk-scanned audiobooks
- **None genre crash**: `categorize_genre(None)` no longer crashes with `AttributeError` — now returns uncategorized
- **Narrator counts SQL**: `/api/narrator-counts` now returns per-narrator counts instead of a single aggregated row (missing `GROUP BY`)

## [7.6.1] - 2026-03-29

### Fixed

- **Credential reset claim flow**: Existing users with reset credentials can now complete the claim process (passkey/TOTP registration). Previously, the claim flow only checked `access_requests` (new users) and rejected existing users from `pending_registrations`
- **Claim URL generation**: Admin credential-reset endpoints now return `/claim.html?username=...&token=...` (browser page) instead of `/auth/register/claim?token=...` (POST-only API endpoint) — fixes 405 Method Not Allowed when navigating to claim URL
- **Token hash mismatch**: All 5 passkey/FIDO2 claim flows stored `hash(full_32_char_token)` but displayed truncated 16-char tokens — claim endpoint hash lookups always failed. Consolidated into `_create_claim_token()` helper that updates the DB hash after truncation
- **CI fix**: Renamed ambiguous single-letter variable `l` to `line` in `test_gunicorn_migration.py` — resolves ruff E741 lint error that caused CI failure in python-security workflow

## [7.6.0] - 2026-03-28

### Added

- **Art Deco UI polish**: Knife switches for marquee/maintenance dismissal, Back Office brass button, Help section door knocker, warm copper/brass/gold link colors replacing browser-default blue
- **Toast deduplication**: 10-second cooldown per unique message+type prevents toast spam during long-running operations

### Changed

- **Scan timeout architecture**: Overall timeout check moved inside the stdout read loop (old `process.wait` was unreachable after blocking read loop); increased to 2 hours for large libraries (437GB+)
- **Operation polling robustness**: `pollOperationStatus` checks `response.ok` before parsing JSON; after 10 consecutive errors, gracefully stops with informational message instead of showing "ID: undefined"

### Fixed

- **Case-insensitive sorting**: Added `COLLATE NOCASE` to all remaining text-column `ORDER BY` clauses — author, narrator, genre, publisher, and series sorts now ignore case
- **GeventWebSocket crash**: Replaced removed `GeventWebSocketWorker` with standard gevent worker — fixes gunicorn startup failure
- **Letter-group filter wrapping**: Fixed A-Z filter buttons wrapping at tablet widths (1024px) — `flex-wrap: nowrap` on `.letter-groups`, vertical stacking on `.filters-container` at 769-1024px
- **Card header truncation**: Added overflow protection (`text-overflow: ellipsis`, `min-width: 0`) to `.card-header` and `.catalog-card` — prevents "SCAN & IMPOR..." truncation
- **Cabinet tabs overflow**: Fixed Back Office tab bar overflow with `flex: 1 1 0; min-width: 0` and ellipsis on tab text

## [7.5.3] - 2026-03-28

### Added

- **Test coverage expansion**: 3305 tests (up from ~2282), 95.66% coverage — comprehensive unit tests for all backend modules
- **v8 version-gated test markers**: `@pytest.mark.v8` auto-skips tests for v8 features when VERSION major < 8, enabling parallel v7/v8 development
- **Phase ST project validation**: `/test --phase=ST` now validates any project's test suite (discoverability, redundancy, fixture conflicts, isolation) in addition to framework self-test

### Fixed

- **Sort options**: Populate name columns (`author_last_name`, etc.) and rebuild junction tables — fixes all author/narrator sort options
- **Artifact cleanup**: Systemic cleanup of orphaned covers, backups, sessions, supplements, and staging files
- **Unused import**: Removed `is_group_name` from `scripts/populate_names.py` (flagged by ruff)

## [7.5.2.1] - 2026-03-27

### Fixed

- **Author deduplication**: Unicode apostrophe/dash variants (curly quotes, en-dashes) now normalize before dedup — eliminates duplicate author entries like "Patrick O'Brian" vs "Patrick O\u2019Brian"
- **Publication date sort**: Grouped author/narrator views now sort books chronologically using COALESCE chain (published_date → release_date → published_year), with title as tiebreaker
- **Narrator enrichment gap**: Audible enrichment now persists narrator metadata to both flat columns and normalized tables — fixes "Unknown Narrator" for newly acquired books like "52 Pickup"

## [7.5.1.3] - 2026-03-27

### Changed

- **Roadmap → Forthcoming**: Renamed all user-facing "Roadmap" labels to "Forthcoming" across help and utilities pages
- **Help header**: Added "Coming soon to your local branch library" link below suggestions button

### Fixed

- **Instance badge** (`shell.html`): Empty red pill visible in production header — CSS `display:inline-block` overrode HTML `hidden` attribute; switched to explicit `style="display:none"`
- **safeFetch misuse** (`utilities.js`): Fixed `deleteRoadmapItem()` and save handler — `safeFetch()` returns parsed JSON, not a Response object

## [7.5.1.2] - 2026-03-27

### Fixed

- **Roadmap admin panel** (`utilities.js`): `loadRoadmapAdmin()` always showed "Failed to load roadmap" because `safeFetch()` returns parsed JSON, not a Response object — removed redundant `.ok` check and double `.json()` parse

## [7.5.1.1] - 2026-03-27

### Fixed

- **Security: CodeQL #372** (`utilities_system.py`): Replace exception text leak with generic error message in Cloudflare API handler
- **Security: CodeQL #373 / ReDoS** (`suggestions.py`): Lazy quantifier in HTML-stripping regex to prevent polynomial backtracking
- **Security: XSS** (`utilities.js`): Escape `file_path` via `escapeHtml()` in duplicate list rendering
- **Legacy cleanup** (`upgrade.sh`): Added `deploy.sh` and `deploy-vm.sh` to legacy file removal list

## [7.5.1] - 2026-03-27

### Added

- **User suggestion comment pad** (`help.html`): Users can submit feature suggestions and comments with an admin notification drawer for reviewing submissions
- **Admin-editable roadmap** (`roadmap.html`): Back Office roadmap page with admin editing capability, `content_type` filter on library, and login redirect fix
- **v8 design spec** (`docs/superpowers/specs/`): Collections overhaul and user preferences design specification for future v8 release

### Changed

- **Isolated audible-cli venv**: `audible-cli` now runs in a separate virtualenv (`/var/lib/audiobooks/audible-venv`) to resolve httpx version conflicts. `install.sh` and `upgrade.sh` manage this venv independently.
- **Art Deco button styling**: Account page buttons (`.btn-primary`, `.btn-secondary`, `.btn-danger`, `.btn-inline`) redesigned with gradient backgrounds, 3D box-shadows, hover lift effects, and active press effects

### Fixed

- **Iframe logout loop**: Shell iframe now redirects `window.top` on auth failure instead of creating nested login pages. Login page includes iframe breakout guard.
- **Suggestion drawer visibility**: `.suggestion-drawer[hidden]` now uses `display: none !important` to prevent flash-of-content
- **Production safety gate** (`upgrade.sh`): Added validation that `--from-project` directory is a real project, not production install path
- **Security: Bandit B310** (`utilities_system.py`): URL scheme validation before `urlopen` for Cloudflare cache purge
- **Security: Bandit B608** (`import_to_db.py`): Column name whitelist for dynamic SQL in enrichment data restore

## [7.5.0] - 2026-03-26

### Added

- **Metadata enrichment suite** (`library/scripts/`): Five new scripts for enriching and verifying audiobook metadata:
  - `enrich_from_audible.py` — queries all Audible API response groups (ratings, categories, reviews, series, language, subtitles, publisher summary, cover URLs, 15+ fields)
  - `enrich_from_isbn.py` — Google Books and Open Library fallback enrichment for books without ASINs
  - `enrich_single.py` — inline enrichment called automatically after each new book is imported
  - `populate_series_from_audible.py` — populate series data from Audible API in bulk
  - `verify_metadata.py` — cross-references embedded file tags vs Audible vs ISBN data, detects conflicts, auto-corrects high-confidence issues
- **Schema expansion** (migration 012): 18 new columns on `audiobooks` table plus `audible_categories` and `editorial_reviews` tables for richer metadata storage
- **Auto-enrichment at import time**: `import_single.py` and `add_new_audiobooks.py` now automatically enrich and verify each new book at import time
- **Cache purge endpoint** (`POST /api/system/purge-cache`): Purges Cloudflare CDN cache and browser Cache API on library Refresh. Authenticates via CF token file.
- **Toast notifications on Refresh**: Library Refresh now shows auto-dismissing toast notifications instead of blocking `alert()` dialogs

### Fixed

- **FTS5 trigger corruption** (migration 013): External content FTS5 tables require `DELETE + INSERT`, not `UPDATE SET`. Was silently corrupting the search index on every book update.
- **Opus metadata date fields**: `metadata_utils.py` now parses `published_year`, `published_date`, and `acquired_date` from `streams[0].tags` so date-based sorting works for Opus files.
- **Upgrade preflight for GitHub check**: `upgrade.sh` GitHub `--check` path now writes `upgrade-preflight.json` so the web UI "Start Upgrade" button is no longer blocked after a successful "Check for Updates". Fixed filename mismatch in `upgrade-helper-process`.
- **audiobook-redirect service at boot**: `install.sh` now explicitly enables `audiobook-redirect` in the `systemctl enable` loop, so HTTP→HTTPS redirect auto-starts after reboot.

## [7.4.2] - 2026-03-25

### Added

- **FIDO2 test flag** (`--fido2`): New pytest flag in `conftest.py` controlling hardware vs. software FIDO2 authenticator. Without `--fido2`, FIDO2 tests run automatically with a software authenticator (sets `FIDO2_SOFTWARE=1`). With `--fido2`, tests require a physical hardware key (e.g., YubiKey). The `--hardware` flag now explicitly excludes FIDO2 tests. Added `hardware_touch_attempt()` helper for hardware key touch retries (up to 3 attempts within 90 seconds).
- **Account button on index.html**: Added My Account button and modal directly to `index.html` so users can manage their account regardless of whether they access the page through the shell wrapper or directly. Account modal CSS extracted from `shell.css` into shared `account.css`.

### Changed

- **TOTP authenticator recommendations**: Updated from Authy to 2FAS (free, open source, multi-platform) across README.md, help.html, register.html, SECURE_REMOTE_ACCESS_SPEC.md, and utilities.js. Authy has ended free multi-device sync; 2FAS is the recommended replacement.

### Fixed

- **Upgrade filepicker "No projects found"**: The project browser in Back Office → System → Upgrade was showing "No projects found" because the API only searched hardcoded paths (`~/projects`, `/opt/projects`) and ignored the directory typed in the input field. Backend now accepts `base_path` query parameter; frontend passes the input value. Also broadened matching to include any directory with a `VERSION` file.
- **upgrade.sh author migration PYTHONPATH**: Fixed `PYTHONPATH` passed to `migrate_to_normalized_authors` — changed from `$target` to `$target/library` and module path from `library.backend.migrations.migrate_to_normalized_authors` to `backend.migrations.migrate_to_normalized_authors`, matching the actual package layout inside the install directory.
- **CI: `test_websocket.py` import error**: Fixed broken import `from library.backend.api_modular.websocket import ConnectionManager` → `from backend.api_modular.websocket import ConnectionManager`, resolving 95-commit CI failure.
- **Security dependency updates** (`requirements.txt`): Added `qrcode[pil]>=8.2` (required for TOTP QR code generation), pinned `requests>=2.32.3` (CVE-2024-47081 path traversal fix). Added corresponding path traversal guard in `utilities_system.py`.
- **Security: path injection in project browser** (`utilities_system.py`): Refactored `list_projects()` to validate user-provided `base_path` against an allowlist of configured safe directories, preventing directory enumeration outside permitted paths. Resolved 6 CodeQL `py/path-injection` HIGH alerts.
- **CI: `test_get_db_returns_connection` failure**: Fixed test to monkeypatch `DB_PATH` to the Flask app's test database, resolving `sqlite3.OperationalError` on GitHub Actions where the default system path doesn't exist.
- **Test reliability: Playwright VM tests**: Added VM reachability check to `test_player_navigation_persistence.py` so tests skip gracefully when the test VM is stopped instead of producing connection errors.
- **Test warnings: custom pytest marks**: Registered `integration`, `fido2`, `hardware`, and `docker` custom marks in `conftest.py` to suppress `PytestUnknownMarkWarning`.

## [7.4.1.2] - 2026-03-25

### Fixed

- **Disappearing account button (root cause: Cloudflare Rocket Loader)**: Rocket Loader was rewriting `<script>` tags in shell.html, deferring `account.js` execution and causing the account button to fail initialization. Disabled Rocket Loader at the Cloudflare zone level. Added `data-cfasync="false"` to all script tags across 7 HTML files as defense in depth.
  Rewrote `account.js` so the button is NEVER hidden -- shows username when authenticated, "Sign In" when not. Added MutationObserver guard against external DOM manipulation.
- **Persistent sessions expiring after 30 days**: "Stay logged in" sessions were silently killed after 30 days of server-side inactivity timeout despite having a 1-year cookie. Persistent sessions now never expire from inactivity — they last until the user explicitly signs out. Session cookie extended to ~10 years.
- **Test assertion for table count**: Updated `test_auth.py` table count from 18 to 19 to account for `user_hidden_books` table added in v7.4.1.1.
- **Test path resolution**: Fixed `test_gunicorn_migration.py` and `test_maintenance_banner.py` to use `Path(__file__).resolve()` instead of hardcoded relative paths that broke when pytest ran from `library/` subdirectory.

## [7.4.1.1] - 2026-03-24

### Added

- **My Library hide/unhide**: Users can hide finished or unwanted books from the My Library view using card checkboxes + Hide/Unhide button. Hidden books are preserved (positions, history, downloads intact) and can be restored from the Hidden view.

### Fixed

- **Upgrade preflight gate lost on page refresh**: `preflightData` was stored only in JS memory — a page refresh forced re-running "Check for Updates" even though the backend still had a valid preflight file. Now hydrates from `/api/system/upgrade/preflight` on page load. Also aligned frontend staleness timeout to match backend (10 min → 30 min).
- **Upgrade maintenance page showed no progress**: Static `maintenance.html` (served by Caddy when API is down) only polled `/api/system/health` — no stage updates during upgrade. Now the upgrade-helper mirrors status to `/etc/caddy/upgrade-status.json` and `maintenance.html` renders live stage progress with checkmarks.
- **Account button permanently hidden after upgrade restart**: `account.js` hid the user profile button on any single `/auth/account` failure with no retry. After API restart, the brief unavailability caused the button to vanish. Added retry logic with backoff (superseded by full rewrite in v7.4.1.2).

## [7.4.1] - 2026-03-24

### Added

- **Web-based admin user management** (USERS tab in Back Office): create users with TOTP/Magic Link/Passkey auth, change username/email, switch auth method, reset credentials, toggle admin/download roles, delete accounts
- **Last-admin guard**: prevents deletion or demotion of the last remaining admin account
- **Audit logging** for all user management actions: actor, target user, action type, details (JSON), timestamp — stored in `audit_log` table (schema version 7)
- **Paginated, filterable audit log** in Back Office USERS tab with notification badge for new entries
- **Real-time WebSocket push** for audit events to connected admin sessions
- **Self-service My Account modal** in shell header: authenticated users change username, email, auth method, or credentials without admin involvement
- **Admin notification helpers**: in-app badge increment and email notification on critical user actions (role changes, deletions)
- **Granular admin user endpoints** (v7.4+): `PUT /auth/admin/users/<id>/username`, `PUT .../email`, `PUT .../roles`, `PUT .../auth-method`, `POST .../reset-credentials`, `DELETE .../delete`, `GET .../audit-log`
- **Self-service endpoints**: `PUT /auth/user/me/username`, `PUT .../email`, `PUT .../auth-method`, `POST .../reset-credentials` with ownership enforcement
- **Database schema v7**: `audit_log` table (actor_id, target_user_id ON DELETE SET NULL, action, details JSON, created_at) and `last_audit_seen_id` column on users
- **Legacy `DELETE /auth/admin/users/<id>`**: now records audit entry and enforces last-admin guard (parity with new endpoint)
- **Auth fixture helpers** (`conftest.py`): `make_admin_client()`, `make_user_client()`, `create_test_user()` for user management test isolation

### Changed

- **`PATCH /auth/admin/users/<id>`** (legacy edit-profile): now records `update_profile` audit log entry and validates username max-length 24 chars
- **USERS tab JS**: edit modal now calls granular endpoints (`/username`, `/email`) instead of the legacy combined PATCH, producing per-field audit entries
- **Username validation**: max length enforced as 24 characters (ASCII printable, 3–24 chars) consistently across backend schema, API validation, and client-side guards in `admin.js` and `account.js`
- **`SCHEMA_VERSION`** bumped to 7 for `audit_log` table and `last_audit_seen_id` column

### Fixed

- **WebSocket double handshake**: Removed `geventwebsocket.handler.WebSocketHandler` from direct `api_server.py` execution — `flask_sock` handles WebSocket upgrades natively; both handlers together caused duplicate 101 responses that corrupted WebSocket framing
- **Proxy WebSocket blocking**: Changed `proxy_server.py` from single-threaded `HTTPServer` to `ThreadingHTTPServer` — active WebSocket tunnels no longer block all other HTTP requests
- **SSL buffer starvation in proxy WebSocket tunnel**: Added `ssl.SSLSocket.pending()` check before `select.select()` — heartbeats arriving through TLS were stuck in the SSL decryption buffer, invisible to `select()`, causing server-side receive timeouts
- **Live Connections always showing 0**: Fixed race condition where `/api/admin/connections` was fetched before WebSocket had time to register; now uses delayed initial fetch, event-driven refresh on WebSocket open, 30-second polling, and refresh on Activity tab click
- **upgrade.sh backup cleanup**: Root-owned `.pyc` files in old backups caused `rm -rf` to fail under `set -e`, silently aborting the upgrade before file sync; added sudo fallback
- **Admin delete endpoint**: JS `usersTab.js` was calling the wrong path (`/delete` missing); now targets the audited `/delete` route correctly
- **Toggle admin/download endpoints**: `toggle_user_admin` and `toggle_user_download` now record audit entries for each role change
- **Legacy `AccessRequestRepository` methods**: relocated from `UserRepository` to correct class; fixed test isolation for `access_requests` table
- **Self-deletion guard**: `admin_delete_user_v2` now checks if actor is deleting their own account and rejects with 400 before last-admin check
- **Access request cleanup**: deleting a user now also removes their pending access requests to prevent orphaned entries
- **Stale docstrings**: `3-32 chars` corrected to `3-24 chars, ASCII printable` in username constraint documentation
- **TOTP QR code display**: Embedded base64 PNG in 6 API endpoints that return TOTP setup data; frontend now uses data: URI for display and download instead of a non-existent image endpoint
- **Unified account button**: Consolidated two separate user buttons (shell.html header + index.html iframe) into a single account button in the shell header with full modal (profile, auth management, contact admin, sign out, delete account)
- **upgrade.sh service restart**: Added root UID detection so `systemctl` runs properly when upgrade.sh is invoked via `sudo` (services were silently not restarting)
- **Stack-trace exposure**: Auth health check endpoint no longer returns raw exception strings in error responses
- **Cache busting**: All HTML files now use consistent `?v=` timestamps across CSS/JS references
- **Tutorial outdated references**: Updated tutorial step targeting removed `#user-menu` element to reference the account button in the header bar
- **Help page**: Updated "Your Profile" section to reflect the new My Account modal
- **CodeQL false positive suppression**: Added `lgtm[]` inline comments to prevent recurring alerts for test code (verify=False, chmod 777) and known-safe production patterns (flask-debug, path-injection)
- **Account panel QR code rendering**: `showSetupResult()` in account.js now displays the QR code image when changing auth method to TOTP (was previously text-only)
- **Dead code cleanup**: Removed ~135 lines of orphaned `.user-menu` CSS from auth.css and dead `getElementById("user-menu")` calls from library.js after v7.4.0 UI migration
- **Exception information exposure**: Duplicate checksum endpoints in duplicates.py no longer return raw `str(e)` in error responses

## [7.3.0.1] - 2026-03-23

### Added

- **Art Deco themed error pages** for Caddy reverse proxy: maintenance (upgrade) page with librarian-on-ladder bookshelf scene and sliding progress bar; unavailable page with librarian-pushing-cart scene and blinking status indicator
- **Generic unavailable page** (`caddy/unavailable.html`) — shown by Caddy on 502/503 when backend is unreachable, with JS health polling (5s) and meta-refresh (30s) fallback for auto-recovery

### Changed

- **Maintenance page** (`caddy/maintenance.html`) restyled from plain dark theme to full Art Deco design matching the app (sunburst panel, gold chevron border, diamond lattice background, Optima font, gold/brass/cream palette)

## [7.3.0] - 2026-03-22

### Added

- **Mandatory preflight check system** (LEAPP-inspired): Upgrades require preflight validation before execution
- **Always-on backup with rolling retention** (keep last 5): Backup is no longer optional
- **`--skip-service-lifecycle`** internal flag for helper-owned lifecycle
- **Full upgrade feature parity in web UI**: Force, major version, and specific version fields
- **GET `/api/system/upgrade/preflight`** endpoint with staleness computation
- **Preflight gate on POST `/api/system/upgrade`**: Blocks upgrades without valid preflight (unless force)
- **Caddy maintenance page** for external visitors during upgrade (auto-reloads via health polling)
- **Resilient browser upgrade overlay** with 9-step progress tracking (tolerates API downtime)
- **Upgrade consistency enforcement rule** (`.claude/rules/upgrade-consistency.md`)

### Changed

- **Helper lifecycle** rewritten to 9-step orchestration with status file durability
- **`--backup` flag** is now a no-op (backup always runs)
- **Upgrade overlay** uses textContent/DOM APIs exclusively (no innerHTML)

### Fixed

- **Service name bug in upgrade-helper-process**: `audiobooks-*` (plural) → `audiobook-*` (singular) — ALL web-triggered service operations were silently failing
- **CSP headers**: Added `wss:` and `ws:` WebSocket schemes to `connect-src` in proxy_server.py (blocked WebSocket connections in strict CSP environments)
- **SQL injection**: Parameterized raw string interpolation in maintenance.py `_get_history()` and `_get_windows()` queries
- **Flask debug bind**: Fixed `app.run(host='localhost')` to `app.run(host='127.0.0.1')` in maintenance.py — `localhost` may resolve to `::1` on IPv6 systems
- **python-security.yml**: Fixed pip-audit invocation path to use venv pip directly
- **ASIN GLOB test**: Corrected `test_audiobooks_extended.py` ASIN pattern from `B0*` to `[AB][0-9A-Z]*` to match real Audible ASIN format
- **Dev DB orphaned refs**: Cleaned stale foreign-key references in audiobooks-dev.db (orphaned edition, position, and hash records)
- **`library/launch-v3.sh`**: Deleted deprecated launch script (replaced by `audiobook.target` systemd service)

## [7.2.1.1] - 2026-03-21

### Added

- **`upgrade.sh --major-version`**: New flag for major version upgrades — forces venv rebuild (removes old deps like waitress, installs new ones), runs config migrations, enables new services
- **`upgrade.sh` audit and cleanup**: Every upgrade now scans for and fixes broken symlinks, orphaned systemd units, stale legacy files, and deprecated config variables
- **`install.sh --fresh-install`**: Reinstall from scratch while preserving audiobook library and user settings (ports, auth, data dirs)
- **Config migration system**: `config-migrations/` directory with numbered idempotent scripts that add new config variables to existing installations
- **`show_usage()`**: Both `upgrade.sh` and `install.sh` now show comprehensive formatted help with `--help`, `-h`, or no arguments

### Changed

- **Documentation**: All Waitress references updated to Gunicorn+geventwebsocket across README, ARCHITECTURE, INSTALL.md, install-services.sh, proxy_server.py
- **`launch-v3.sh`**: Marked as deprecated with notice pointing to systemd services
- **`audiobooks.conf.example`**: Added `AUDIOBOOKS_RUN_DIR` setting

## [7.2.1] - 2026-03-21

### Fixed

- **Maint Sched tab never initialized**: MutationObserver watched `style` attribute changes but the tab system uses `classList.toggle("active")` — `initMaintSched()` was dead code, so task dropdown was always empty and schedule toggle never worked
- **Task Type dropdown empty**: Added `credentials: "same-origin"` to all fetch calls, placeholder option, and error state instead of silent `.catch()`
- **Dates labeled "(UTC)"**: Removed misleading label — `datetime-local` input works in the user's local timezone; added helper text clarifying automatic conversion
- **Datetime picker not discoverable**: Added explicit "Pick" button calling `showPicker()` and styled `::-webkit-calendar-picker-indicator` with `invert` filter for dark theme visibility
- **Cron scheduling hidden**: Promoted from buried radio button under Recurring to top-level "Cron (advanced)" dropdown option with inline format examples
- **Announcement banner not activating**: `sendMessage()` now dispatches `CustomEvent` directly after POST; added `visibilitychange` re-fetch for tab-switch catch-up

### Changed

- **Cache-Control headers**: Proxy now sends `no-cache` for HTML (revalidate each request), `immutable, max-age=1yr` for versioned JS/CSS (`?v=`), `max-age=5min` for unversioned JS/CSS, `max-age=1day` for images/fonts
- **Cache-busting**: Added `?v=` parameters to all new JS/CSS assets (maint-sched.js, websocket.js, maintenance-banner.js, maintenance-banner.css)

## [7.2.0] - 2026-03-21

### Added

- **Maintenance scheduling system**: Cron-based automated task execution with 5 built-in tasks (db_vacuum, db_integrity, db_backup, library_scan, hash_verify)
- **WebSocket infrastructure**: Migrated from Waitress to Gunicorn+geventwebsocket for real-time bidirectional communication
- **Maintenance announcement banner**: Pulsing indicator with expandable panel, SVG knife switch dismiss control, Web Audio API synthesized sounds
- **Maintenance scheduler daemon**: `audiobook-scheduler.service` with file lock, notification queue, and graceful shutdown
- **Admin Maint Sched tab**: Full CRUD for maintenance windows, manual announcements, execution history
- **Notification bridge**: Gevent greenlet polls DB every 5s, broadcasts to WebSocket clients
- **Proxy WebSocket tunneling**: Raw TCP socket relay in proxy_server.py for WebSocket upgrade requests

### Changed

- **API server**: Migrated from Waitress to Gunicorn with `GeventWebSocketWorker` (`-w 1` hard constraint for in-memory connection manager)
- **Docker entrypoint**: Updated from Waitress to Gunicorn startup
- **Requirements**: Replaced `waitress` with `gunicorn`, `gevent`, `gevent-websocket`, `flask-sock`, `croniter`

## [7.1.3.4] - 2026-03-20

### Fixed

- **Systemd restart resilience**: Increased `StartLimitIntervalSec` from 60s to 300s and `RestartSec` to 30s across all long-running services (api, proxy, redirect, converter, mover) — services that depend on slow RAID array mounts were hitting the start limit and locking out permanently at boot

## [7.1.3.3] - 2026-03-19

### Changed

- **Play always resumes**: Play button now always resumes from the user's last saved position — removed the separate Resume button from all views (grid cards, book detail modal, edition view, grouped view) as unnecessary UX clutter
- **Position threshold lowered**: Save/resume position threshold reduced from 30 seconds to 5 seconds across the entire stack (frontend save guards, frontend position reader, backend API validation)

### Fixed

- **Position lost on scrub/skip**: Scrubbing the progress bar, pressing +30s/-30s skip buttons, or using media session seek controls now immediately saves position to localStorage and queues API sync — previously these operations only modified `audio.currentTime` without persisting, so closing the browser after scrubbing while paused would lose the position entirely
- **Position save interval**: Reduced localStorage save interval from 30s to 5s and API save delay from 15s to 5s for more frequent persistence during playback
- **CRLF injection sanitization**: Strip `\r` and `\n` from query string in `proxy_server.py` redirect to prevent HTTP response splitting (CodeQL #315)
- **Docker CVE pins**: Add `pyopenssl>=26.0.0` (CVE-2026-27448, CVE-2026-27459) and bump `pyasn1>=0.6.3` in `requirements-docker.txt`
- **Unused import**: Remove unused `auth_if_enabled` import from `utilities_system.py`

## [7.1.3.2] - 2026-03-18

### Fixed

- **Resume button missing on mobile**: Scoped `.btn-resume` and `.btn-download` CSS hide rules to `.book-card` only — the book detail modal Resume button was hidden on all mobile browsers (Android Chrome/Brave/Firefox, iOS Safari/iPadOS) due to unscoped `display: none !important` in responsive breakpoints
- **Book detail modal obscured by browser chrome**: Changed modal from bottom-sheet (`align-items: flex-end`) to centered layout with safe area inset padding on all edges — the Play/Resume buttons were hidden behind mobile browser navigation bars
- **Comprehensive safe area audit**: Added `env(safe-area-inset-*)` and `--browser-chrome-bottom` protection to all fixed/edge-touching elements across 8 CSS files: modals, sidebar, auth pages, user dropdown menu, backoffice toasts/modals, help tooltips, tutorial tooltips, and help page

## [7.1.3.1] - 2026-03-18

### Fixed

- **Version endpoint auth**: Removed `@auth_if_enabled` from `/api/system/version` — the About page fetches version without authentication, so the endpoint must be public. Previously displayed "Unknown" for unauthenticated visitors
- **Path info leak**: Removed `project_root` from version API response — internal filesystem paths should not be exposed to unauthenticated users

## [7.1.3] - 2026-03-18

### Fixed

- **Mobile viewport**: Shell layout uses `visualViewport` API with dynamic `--app-height` and `postMessage` to communicate browser chrome offset to iframe, preventing mobile browser bottom bars from obscuring UI (Resume button, scrubber, player controls)
- **Clean URL (complete fix)**: All auth pages (`login.html`, `verify.html`, `claim.html`) and autoplay redirect now navigate to `/` instead of `shell.html`, ensuring browser address bar always shows the clean canonical URL
- **Proxy query string handling**: `proxy_server.py` now uses `urlparse` to separate path from query string, correctly serving `/?autoplay=...` and preserving query strings across `/shell.html` → `/` redirects
- **Continue badge removed**: Removed "Continue" text badge overlay from book cover art images — the Resume button is sufficient indication of saved position

## [7.1.2.1] - 2026-03-17

### Added

- **Cover Art Resolver**: New tiered external cover art resolver (`scanner/utils/cover_resolver.py`) fetches missing covers from Audible CDN (by ASIN), Open Library API, and Google Books API as a fallback when embedded and sidecar covers are absent

### Changed

- **Clean URL**: Web proxy now serves shell.html content directly at `/` instead of 302 redirect; `/shell.html` returns 301 → `/` for clean browser URLs

### Fixed

- **Mobile player clipping**: Added `env(safe-area-inset-bottom)` CSS padding to shell player to prevent bottom browser chrome from covering the scrub bar on mobile devices

## [7.1.2] - 2026-03-16

### Fixed

- **Critical: Position save reset bug** — Playback position could reset to 0:00 when auto-save fired at the start of playback (e.g., pausing then resuming "A Dirty Job" lost 6h+ of progress). Root cause: `onTimeUpdate()` auto-save guard used `> 0` instead of `> 30`, allowing near-zero positions (168ms) to overwrite real saved positions when audio restarts from the beginning
- **Frontend defense-in-depth** — All position save paths (auto-save, pause, book-switch, page-close, `savePosition()`, `flushToAPI()`) now guard against positions < 30s, consistent with the read-side filter
- **Backend defense-in-depth** — API endpoint `PUT /api/position/<id>` now rejects positions 1–29999ms with HTTP 422, preventing near-zero positions from reaching the database regardless of frontend behavior (position 0 is still allowed for intentional clear on book completion)
- **Reset auto-save timer on book switch** — `_lastSaveTime` is now reset in `playBook()` so auto-save doesn't fire immediately with a stale timer when restarting a book

## [7.1.1.1] - 2026-03-16

### Changed

- **Cloudflare credentials**: Cache purge script and upgrade.sh now source credentials from `~/.config/api-keys.env` (shared with cloudflare-manager) instead of requiring a dedicated token file at `/etc/audiobooks/cloudflare-api-token`
- **Zone ID hardcoded**: the Cloudflare zone ID is now hardcoded, eliminating an unnecessary API lookup on every purge
- **Config cleanup**: Removed `CF_TOKEN_FILE` from `audiobook-config.sh` (no longer needed)

## [7.1.1] - 2026-03-16

### Added

- **3D Cuboid Buttons**: All buttons throughout the entire UI now have a pronounced 3D cuboid appearance with visible colored wall shadows (dark brown walls, gold highlights) — main library, back office, admin panel, player, sidebar, modals, help, tutorial, auth, and shell pages
- **Tab Color Identity**: BROWSE ALL tab has distinct gold identity; MY LIBRARY tab has distinct emerald identity for visual differentiation
- **Cloudflare Cache Purge Script**: New `audiobook-purge-cache` standalone script for manual CDN cache purging with auto-detected zone ID, selective URL purging, and quiet mode for scripting
- **Upgrade Cache Purge**: `upgrade.sh` now automatically purges Cloudflare CDN cache after both local and remote deployments (non-fatal — skips if no API token configured)
- **Config Variables**: Added `CF_TOKEN_FILE` and `CF_ZONE_ID` to `audiobook-config.sh` for Cloudflare CDN integration

### Changed

- **3D Shadow System**: Replaced invisible `rgba(0,0,0,...)` box-shadows with colored wall shadows (`#4a3520`, `#6b5030`, `#3a2810`) that are visible on the dark Art Deco theme
- **Cache Busters**: Switched from semantic version strings (`?v=7.1.3`) to timestamp-based cache busters (`?v=1773686866`) across all 13 HTML files and all CSS `@import` chains to reliably bypass Cloudflare CDN caching

### Fixed

- **CSS Cache Chain**: Fixed `@import` cache-buster mismatch where HTML `<link>` tags had updated versions but inner CSS `@import` statements still referenced old versions, causing Cloudflare to serve stale theme CSS
- **Scrub Bar & Position Saving**: Fixed player scrub bar, position saving, and Resume button functionality (committed in prior session as d548ed2)

## [7.1.0] - 2026-03-14

### Added

- **Help Page**: Added FAQ section with 10 common questions about the library (multi-device sync, downloads, grouped vs sorted view, collections, media keys, etc.)
- **Help Page**: Added Grouped View documentation to the sorting section explaining collapsible author/narrator headers
- **Tutorial**: Updated Sort Options step to mention grouped view feature

### Changed

- **Documentation**: Comprehensive audit of all documentation for v7.0.0-v7.0.2 changes — updated README, ARCHITECTURE, CONTRIBUTING, INSTALL, QUICKSTART, UPGRADE_GUIDE, and API docs with multi-author normalization, grouped views, admin endpoints, and normalized database tables
- **Documentation**: Fixed stale port references (5000 → 5001) and removed obsolete `api.py` references in library docs
- **Description**: Updated project description to reflect removal of Audible sync (removed in v6.3.0); now reads "Self-hosted audiobook library browser with conversion, web player, and optional Audible downloading"
- **Help Page**: Updated cache busters from v7.0.0 to v7.0.2

## [7.0.2] - 2026-03-14

### Fixed

- Fixed `upgrade.sh --from-github` failing with "Invalid target directory" due to 0-indexed array bug in `find_installed_dir()` (`${found[1]}` → `${found[0]}`)

## [7.0.1] - 2026-03-14

### Fixed

- Updated `install-manifest.json` with BTRFS subvolume entries for `/var/lib/audiobooks` and `/etc/audiobooks`
- Updated ARCHITECTURE.md recommended subvolume layout to reflect NVMe-backed state and config directories
- Resolved all 343 E501 line-too-long violations across 70+ files (88 char limit)
- Added `defusedxml` for safe XML parsing in librivox_downloader.py (S314 security fix)
- Fixed `from library.` import paths that failed under pytest (ModuleNotFoundError)
- Updated hardcoded-path test scanner to handle multi-line `environ.get()` calls

## [7.0.0] - 2026-03-13

### Added

- **Multi-author/narrator normalization**: New `authors`, `narrators`, `book_authors`, and `book_narrators` tables provide proper many-to-many relationships. Books with multiple authors (e.g., "Stephen King, Peter Straub") now have each author as a separate, sortable entity.
- **Name parser module** (`name_parser.py`): Three-tier metadata extraction — structured tags, delimiter splitting (semicolons, "and", "&"), and comma disambiguation ("Last, First" vs "Author1, Author2"). Handles group names (Full Cast, BBC Radio), compound last names (de, van, von, le), and role suffixes.
- **Grouped sort view**: New "Author (Grouped A-Z)" and "Narrator (Grouped A-Z)" sort options in the frontend. Books appear under collapsible author/narrator headers with Art Deco styling. Multi-author books appear under each author group.
- **Grouped API endpoint**: `GET /api/audiobooks/grouped?by=author|narrator` returns books grouped by normalized author/narrator with sort_name ordering and orphan "Unknown" group.
- **Enriched flat API**: `/api/audiobooks` response now includes `authors` and `narrators` arrays alongside existing flat string fields for backward compatibility.
- **Admin correction endpoints**: `PUT /api/admin/authors/<id>` (rename), `POST /api/admin/authors/merge` (merge duplicates), `PUT /api/admin/books/<id>/authors` (reassign). Symmetric endpoints for narrators. All operations regenerate flat text columns.
- **Schema migration** (`011_multi_author_narrator.sql`): DDL for normalized tables with foreign keys and indices. Applied automatically during `upgrade.sh`.
- **Data migration** (`migrate_to_normalized_authors.py`): Idempotent script parses flat author/narrator columns and populates junction tables. Group name redirection ensures entities like "Full Cast" are always classified as narrators.

### Changed

- **Author/narrator sidebar filter**: Now displays individual names from normalized `authors`/`narrators` tables instead of raw composite strings from flat columns. 572 individual authors (was 138 composite strings). Sorted by last name.
- **Author/narrator book filtering**: Selecting an author in the sidebar now uses junction table JOINs for exact matching, finding all books linked to that author — including multi-author books.
- **Narrator counts**: `/api/narrator-counts` now uses normalized narrator table for accurate per-narrator book counts.
- **upgrade.sh**: Now detects and applies database schema migrations automatically. Checks for `authors` table existence before applying DDL, runs data migration if tables are empty. `--force` flag now forwarded to remote SSH deploys.
- **Cache busting**: All CSS/JS version strings updated to `v=7.0.0` across all HTML files and CSS `@import` chain.

### Fixed

- **Role suffix exclusion**: Names with role suffixes (translator, editor, foreword, illustrator, etc.) are excluded from the authors table during migration. 43 entries like "Frances Riddle - translator" properly filtered.
- **Schema migration reliability**: `apply_schema_migrations()` extracted as standalone function, runs even when versions are identical (handles cases where code was deployed but migration didn't run). Fixed quote stripping from `AUDIOBOOKS_DATABASE` config value.

## [6.7.2.4] - 2026-03-05

### Fixed

- **UTC timezone label**: Invitation timestamps in admin UI now display "UTC" suffix so admins don't mistake UTC times for local time
- **Cache-buster sync**: Updated `?v=` query strings to 6.7.2.4 across all 12 HTML files and CSS `@import` chain (stale at 6.7.2.2, caused browser to serve cached JS without invitation timestamp feature)

## [6.7.2.3] - 2026-03-05

### Added

- **Back office invitation timestamps**: Admin user list now shows "Invited: [date]" and "Expires/Expired: [date]" for users who haven't logged in yet, replacing the uninformative "Never" label. Expired invitations display in red, pending ones in yellow.
- **API invitation data**: `/auth/admin/users` endpoint now includes `invite_expires_at` and `invite_expired` fields for unclaimed invitations, sourcing expiry from `pending_recovery` (magic link) or `access_requests` (TOTP/passkey)

## [6.7.2.2] - 2026-03-03

### Fixed

- **Marquee ticker mode**: When few new books don't fill the viewport, marquee now uses a single-pass news-ticker scroll (right-to-left, no visible duplication) instead of the 2-copy infinite loop. Classic seamless scroll still activates when content fills or overflows the viewport.
- **Cache-buster sync**: Updated `?v=` query strings to 6.7.2.2 across all 12 HTML files and CSS `@import` chain (were stale at 6.6.3 or 6.7.2)
- **Backup code recovery**: Fixed login.html backup code form calling non-existent `/auth/login/backup` — now correctly calls `/auth/recover/backup-code` and displays new TOTP credentials
- **JS formatting**: Auto-formatted all 7 JavaScript files with Prettier for consistent style

## [6.7.2.1] - 2026-03-03

### Fixed

- **Marquee viewport fill**: New books marquee now measures one cycle's width and repeats content enough times to always overflow the viewport, eliminating visible duplication when only 1-2 books are new

## [6.7.2] - 2026-03-02

### Added

- **Mobile book detail bottom-sheet**: Tapping compact book cards on mobile (≤480px or landscape) opens a slide-up modal showing full details — cover art, title, author, narrator, format, duration, progress, and Play/Resume/Download buttons
- **Compact card tap handler**: Event delegation on book grid detects compact layout via `matchMedia` and routes taps to the detail modal instead of default card behavior

### Fixed

- **Double-click Play bug**: Fixed the root cause of needing to click Play twice — `shellPlay()` now preserves play intent via `sessionStorage` when redirecting from bare `index.html` to `shell.html`, and `shell.js` picks up the autoplay parameter on load
- **Player bar layout shift**: Shell player bar now overlays content (position: fixed, z-index: 9999) instead of shrinking the iframe from 100% to `calc(100% - 80px)`, eliminating the visual "refresh" that users perceived as the first click failing
- **Dev Caddyfile**: Changed `try_files` fallback from `/index.html` to `/shell.html` (correct entry point) and `X-Frame-Options` from `DENY` to `SAMEORIGIN` (allows same-origin iframe embedding)
- **Landscape media query desktop leak**: Added `max-width` constraints to landscape-orientation media queries (`960px` and `1024px`) so they no longer match desktop browser windows that happen to have a landscape aspect ratio

## [6.7.1.5] - 2026-03-01

### Fixed

- **Audit fixes**: Version sync across Dockerfile, install-manifest, SECURITY.md; Docker env var bridging for `HTTP_REDIRECT_PORT`/`HTTP_REDIRECT_ENABLED`; shellcheck fixes (SC2076, SC2064, SC2120); auth.db backup retention (keep 5); `LimitNOFILE=65536` for API service; marshmallow minimum bumped to >=4.0.0
- **Test coverage**: Fixed 2 skipped supplement scan tests — replaced stale mock targets with real filesystem operations, bringing test count from 1415 to 1417
- **Code formatting**: 16 Python files reformatted with ruff

## [6.7.1.4] - 2026-03-01

### Fixed

- **Mobile responsive overhaul**: Complete rework of phone viewport layouts — portrait shows 4-column dense grid with 40px icon covers, wrapping non-bold titles, and only title/author/play visible. Landscape (≤700px height) shows 10-column dense grid with same compact treatment. Small phones (≤360px) inherit compact rules cleanly. Desktop unchanged.
- **CSS cascade priority**: Fixed responsive.css overrides being ignored on mobile — `@import` cascade order caused library.css base rules to win at equal specificity. All mobile overrides now use `!important` to compensate (documented in CSS comments).
- **Dead CSS cleanup**: Removed conflicting card/cover/title rules in Section F (≤360px) that were overridden by Section E2's `!important` rules at ≤480px.

## [6.7.1.3] - 2026-02-28

### Fixed

- **Play/resume plumbing**: Fixed `shellPlay()` ignoring the `resume` parameter — both Play and Resume buttons previously did the same thing. Resume now correctly restores saved position; Play starts fresh. Same-book unpause short-circuits without reloading.
- **upgrade.sh service restart safety**: Added EXIT trap with dirty-flag pattern so services always restart if the script dies mid-upgrade (previously `set -e` could kill the script between `stop_services` and `start_services`, leaving services dead — caused production 502)
- **Genre scanner→importer disconnect**: Connected scanner genre output (`genre` field) to importer genre input (`genres` field) so scanned genre data actually populates the database
- **NAMESPACE crash**: Prevented API service crash when `library/data` directory is missing on fresh installs

## [6.7.1.2] - 2026-02-27

### Fixed

- **Shell script permissions**: `upgrade.sh` now ensures all `.sh` files are world-readable (755) after upgrade — fixes `/etc/profile.d` scripts failing to `source` shared libraries like `audiobook-config.sh` when permissions were 711

### Changed

- **ARMv7 homage**: Added a tribute to 32-bit ARM users in README

## [6.7.1.1] - 2026-02-27

### Changed

- **Drop ARM/v7 platform support**: Removed `linux/arm/v7` from Docker multi-arch builds — `sqlcipher3` package's Conan build system does not support the armv7l architecture, causing CI build failures on v6.7.0.2 and v6.7.1
- **Docker platforms**: Now builds for `linux/amd64` and `linux/arm64` only (x86-64 and 64-bit ARM including Apple Silicon, Raspberry Pi 3/4/5)

### Fixed

- **Docker CI build failure**: Resolved `sqlcipher3` arm/v7 build error that blocked Docker image publishing for v6.7.0.2 and v6.7.1

## [6.7.1] - 2026-02-27

### Fixed

- **Cloudflare 524 timeout**: Resolved origin server timeout when navigating from audio player back to library — Waitress thread starvation caused by audio streaming holding worker threads during playback
- **SQLite WAL mode**: Enabled Write-Ahead Logging on all API database connections so position sync writes no longer block library page reads
- **SQLite performance**: Added `synchronous=NORMAL`, `cache_size=8MB`, and `busy_timeout=5s` pragmas across all API connection factories
- **N+1 query elimination**: Replaced per-book query loop in `GET /api/audiobooks` (300 queries per page) with 6 batch queries using `WHERE IN` for genres, eras, topics, supplements, and edition detection
- **Thread capacity**: Increased Waitress worker threads from 4 to 16 to handle concurrent audio streams alongside API requests

## [6.7.0.3] - 2026-02-27

### Fixed

- **Play button regression**: Resolved play button failures in shell+iframe architecture — buttons (play, pause, resume, download) stopped working between v6.6.6.1 and v6.7.0.2
- **postMessage bridge**: Replaced cross-frame postMessage with direct `window.parent.shellPlayer` access (Cloudflare proxy chain blocked postMessage)
- **Shell player scope**: Changed `let shellPlayer` to `var shellPlayer` so it's accessible as a `window` property from the iframe (root cause of two-click play bug)
- **Book property normalization**: Normalized API property names (`id`/`cover_path` vs `bookId`/`coverUrl`) in shell player
- **User gesture window**: Reordered `playBook()` to call `audio.play()` before async `getBestPosition()` to preserve browser autoplay gesture activation
- **Button text scaling**: Added CSS container queries with `clamp()` font-size to prevent button text truncation on narrow cards
- **Audio CORS**: Removed unnecessary `crossOrigin='anonymous'` attribute on audio element (same-origin streaming)
- **Cache-busting**: Bumped query params to `?v=6.7.0.5` across shell.html and index.html to bypass Cloudflare edge cache

## [6.7.0.2] - 2026-02-26

### Added

- **Streaming-only note**: Help page Audio Player section now explains that The Library streams from server storage and cannot access user-side files, with link to Downloads section
- **Offline player recommendations**: Help page Downloads section recommends audiobook players per platform (VLC, foobar2000, IINA, Celluloid, BookMobile, Smart AudioBook Player) for Windows, Mac, Linux, iOS, and Android
- **Download tutorial step**: Interactive tutorial now includes an optional step for the Download button explaining the streaming-only design

### Changed

- **Download button tooltip**: Updated to explain streaming-only design and recommend local players for offline listening

## [6.7.0.1] - 2026-02-25

### Added

- **Docker ARM/v7 support**: Docker images now build for linux/amd64, linux/arm64, and linux/arm/v7 (covers Raspberry Pi and other 32-bit ARM devices)

### Changed

- **Production data isolation rules**: Clarified test/QA isolation boundary — no live mounts to production storage (copies are fine); added release leak prevention safeguards for licensed content

## [6.7.0] - 2026-02-25

### Added

- **Persistent Player**: New shell+iframe architecture — audio playback persists across page navigation. `shell.html` wraps content in an iframe while keeping `<audio>` element and player controls in the parent frame
- **Shell Player**: Full-featured player bar with play/pause, rewind/forward 30s, speed cycling (0.5-2.5x), volume, progress scrubbing, close button
- **Media Session API**: Lockscreen/notification controls for audio playback
- **postMessage Bridge**: Bidirectional communication between shell and iframe content pages for play/pause/seek/playerState
- **iframe Link Safety**: Auth page links from content pages use `target="_top"` to navigate out of iframe; JS redirects use `window.top.location.href`

### Changed

- **Security Headers**: X-Frame-Options changed from `DENY` to `SAMEORIGIN`; CSP updated with `frame-ancestors 'self'` and `frame-src 'self'` to allow same-origin iframe embedding
- **Login Flow**: Auth pages (login, claim, verify) now redirect to `shell.html` instead of `index.html`

### Fixed

- **My Library**: Added `credentials: 'include'` to `savePositionToAPI()` and `getPositionFromAPI()` — session cookies were not sent, server saw unauthenticated requests, and My Library appeared empty for all users
- **Button Spinners**: Fixed `.button-loading` spinners visible before user interaction on login/claim pages — `display: inline-flex` was overriding HTML `hidden` attribute

### Removed

- **Audible Sync**: Removed dead frontend Audible sync code (~80 lines) — `syncWithAudible()`, timer management, and all call sites. Backend was already cleaned up
- **AudioPlayer/PlaybackManager**: Removed from `library.js` (moved to `shell.js` as `ShellPlayer`); removed `<audio>` element and player overlay from `index.html`

## [6.6.7] - 2026-02-25

### Fixed

- **Admin UI**: Resolved audiobook titles in admin activity log — denormalized title into auth DB at event time instead of relying on cross-DB ID lookups that break after library reimport

## [6.6.6.1] - 2026-02-25

### Fixed

- **Upgrade**: Service detection grep pattern `audiobooks` → `audiobook-` to match actual unit names — stop/start were silently skipping all service management during upgrades
- **Upgrade**: Added `*.target` to systemd unit file deployment glob — `audiobook.target` was not being copied to `/etc/systemd/system/`
- **Scripts**: Converted 28 remaining zsh `read -r "var?prompt"` instances to bash `read -r -p "prompt" var` across install.sh (13), uninstall.sh (3), upgrade.sh (2), install-user.sh (4), migrate-api.sh (1), install-services.sh (4) — interactive prompts were silently broken since bash conversion
- **CI**: Removed stale "Install zsh" step from release.yml (all scripts use bash since v6.6.5)

## [6.6.6] - 2026-02-24

### Changed

- **Auth**: Username limits changed from 5-16 to 3-24 characters — updated SQL schema, migrations, Python backend, CLI, JavaScript frontend, HTML forms, and tests

### Fixed

- **Scripts**: Replaced all zsh `${0:A:h}` syntax with bash `$(dirname "$(readlink -f "$0")")` in 9 wrapper scripts — broke all CLI commands when called via symlinks
- **Scripts**: Removed `local` keyword outside function scope (SC2168) in `move-staged-audiobooks` and `monitor-audiobook-conversion` — `local` only works inside functions in bash
- **Scripts**: Fixed `find-duplicate-sources` crash on empty Sources directory — empty associative array triggered `set -u` unbound variable error
- **Scripts**: `audiobook-help` now sources config to display resolved paths instead of literal `$VARIABLE` names
- **Install**: Fixed `((issues_found++))` → `((issues_found++)) || true` in `install.sh` (8 locations) and `migrate-api.sh` (3 locations) — bash arithmetic `((0++))` returns exit code 1, killing scripts under `set -e`
- **Install**: `chown /var/log/audiobooks` for audiobooks user, source files get 644 and shell scripts get 755 permissions on deploy
- **Install**: Fixed `lib/audiobook-config.sh` permissions from 711 to 755; fixed 21 source files from 600 to 644
- **Install**: Added `chown audiobooks:audiobooks` for data subdirectories (`Library/`, `Sources/`, `Supplements/`) — were created as root-owned, blocking service writes
- **Install**: `embed-cover-art.py` wrapper now uses venv Python for mutagen dependency instead of system Python
- **Install**: Added `DATA_DIR="/var/lib/audiobooks/data"` to generated `audiobooks.conf` and create `.index` directory with proper ownership
- **Install**: Wrapper script templates in `install.sh` and `install-user.sh` now generate `#!/bin/bash` shebangs
- **Manifest**: Fixed `install-manifest.json` DB path to `/var/lib/audiobooks/audiobooks.db`
- **Converter**: Fixed critical `$AAXC_FILE` → `$SOURCE_FILE` variable in 3 locations — was causing stale queue entries and re-processing of already-converted files
- **Converter**: Changed shebang to `#!/bin/bash` (required for `export -f` function exports)
- **Services**: Added `RequiresMountsFor=/srv/audiobooks` to mover service to prevent race conditions at boot
- **Systemd**: Moved `StartLimitIntervalSec`/`StartLimitBurst` from `[Service]` to `[Unit]` section in `audiobook-api.service` — systemd was ignoring these directives with warnings when placed in `[Service]`
- **Systemd**: `audiobook-proxy.service` uses venv Python (`/opt/audiobooks/library/venv/bin/python`) instead of system Python
- **Proxy**: Removed duplicate CORS headers from proxy error responses
- **Mover**: `move-staged-audiobooks` now uses venv Python for `import_single.py`
- **Shell**: Reverted all 35 scripts from `#!/usr/bin/env zsh` back to `#!/bin/bash` — bash is the universal Linux standard, maximizes portability across distros
- **Shell**: Removed all zsh-specific workarounds (reserved variable comments, echo JSON corruption notes, `${0:A:h}` syntax)
- **Shell**: Simplified `audiobook-config.sh` source guard from dual bash/zsh to bash-only
- **Shell**: Converted all zsh syntax to bash equivalents — `${(L)var}` → `${var,,}`, `typeset -A` → `declare -A`, `${(@kv)}` → `${!array[@]}`, `(N)` → `shopt -s nullglob`
- **Upgrade**: Added `audiobook-downloader.timer` and `audiobook-shutdown-saver` to upgrade.sh service stop/start lists
- **Uninstall**: Replaced `arr=($(cmd))` with `mapfile -t arr < <(cmd)` to fix ShellCheck SC2207 word splitting
- **CI**: Added `libsqlcipher-dev` system dependency for Python tests

### Added

- **CI**: ShellCheck linting in GitHub Actions — catches shell script errors at PR time

## [6.6.5.1] - 2026-02-24

### Changed

- **Auth**: Unified all invitation expiry to 48 hours — TOTP/passkey claim tokens now store `claim_expires_at` in `access_requests` table; magic link invitations changed from 24h to 48h
- **Auth**: All invitation email templates updated with correct 48-hour expiry notice
- **Auth**: Added `claim_expires_at` column to `access_requests` table with automatic migration

## [6.6.5] - 2026-02-24

### Added

- **Collections**: "Lectures" collection (Feynman Physics x4, Carol Ann Lloyd x1) with `bypasses_filter=True`

### Changed

- **Library**: Lectures and Great Courses content hidden from main library — only visible through dedicated collections
- **Collections**: Great Courses collection updated with `bypasses_filter=True`
- **Collections**: "Podcasts & Shows" query updated to also exclude Lecture content type

### Fixed

- **Cover Art**: Standalone cover recovery — scanner now finds standalone `.jpg`/`.png` files (extracted by converter) and copies them to `.covers/` cache when no embedded cover art exists in Opus files. Recovers 645 of 646 previously missing covers
- **Converter**: Added `VENV_PYTHON` variable for cover art embedding — `embed_ogg_cover()` now uses the venv Python (which has mutagen) instead of bare `python3`

## [6.6.4] - 2026-02-24

### Added

- **Collections**: "Podcasts & Shows" collection with `bypasses_filter=True` for non-audiobook content types (Podcast, Show, Episode, Radio/TV)
- **Scripts**: `populate_content_types.py` — queries Audible API library + catalog to tag content types

### Changed

- **Converter**: Only processes DRM-encrypted formats (AAXC/AAX/AA); playable formats (MP3, M4A, etc.) are skipped with a message instead of silently ignored

### Fixed

- **Config**: Bash/zsh compatibility in `audiobook-config.sh` — detects `BASH_SOURCE[0]` before falling back to zsh `${0:A:h}`, preventing unbound variable errors in bash scripts with `set -u`
- **Service**: Removed vestigial `/opt/audiobooks/library/data` from `ReadWritePaths` that caused 230+ namespace failures when directory didn't exist under `ProtectSystem=strict`
- **Service**: Added `StartLimitBurst=5`/`StartLimitIntervalSec=60` to prevent rapid restart loops
- **Service**: Changed proxy `Requires` to `PartOf` so proxy restarts with API service
- **Converter**: Fixed queue builder prefix title matching — added word-boundary enforcement so "trial" no longer false-matches "trials of koli"
- **Install**: `ReadWritePaths` patching in `install.sh` and `upgrade.sh` when `AUDIOBOOKS_DATA` differs from `/srv/audiobooks`
- **Cover Art**: Warning when ffmpeg succeeds but cover file not created (ProtectSystem=strict silently blocks writes)

## [6.6.3] - 2026-02-23

### Added

- **Collections**: Restructured from flat list to hierarchical tree with 18 top-level genres and 35 subgenre children (53 navigable items). Categories: special, main, nonfiction, subgenre
- **Collections**: Collapsible sidebar navigation — parent genres have toggle arrows for expand/collapse of subgenre branches
- **Collections**: New genres: Romance, Politics & Social Sciences, Religion & Spirituality, Young Adult, plus subgenres (Police Procedurals, Espionage, Hard-Boiled, Noir, Space Opera, Dystopian, Post-Apocalyptic, etc.)

### Changed

- **UI**: Replaced fixed font-size/padding/gap values with CSS `clamp()` across all 9 CSS files for smooth fluid scaling at any viewport size
- **UI**: Removed redundant breakpoint overrides — breakpoints now only handle structural layout changes (flex-direction, grid columns, element hiding)
- **UI**: Wrapped grid `minmax()` with `min()` to prevent horizontal overflow on narrow screens

### Fixed

- **UI**: Eliminated jarring layout jumps between breakpoints on mobile and tablet viewports
- **Deploy**: Consolidated `deploy.sh` and `deploy-vm.sh` into `upgrade.sh` with `--remote`, `--user`, and `--yes` flags

## [6.6.2.6] - 2026-02-23

### Fixed

- **Deploy**: Fixed all deployment scripts (`deploy.sh`, `install.sh`, `upgrade.sh`) using pyenv shim for venv creation — symlinks into `/home/` are inaccessible under systemd `ProtectHome=yes`, causing API crash-loops. Now explicitly uses system Python (`/usr/bin/python3.14`) with broken-venv and `/home/`-path detection
- **Deploy**: Added `--exclude='venv'` to `deploy-vm.sh` rsync to prevent overwriting production venvs with dev pyenv-based venvs
- **Upgrade**: Added post-upgrade venv health check to `upgrade.sh` — detects broken symlinks and pyenv paths, recreates with system Python and reinstalls dependencies

## [6.6.2.5] - 2026-02-23

### Fixed

- **Collections**: Fixed historical-fiction collection returning 0 results — was using `genre_query('Fiction')` (non-existent genre) instead of `genre_query("Historical Fiction")` (now returns 102 books)
- **Collections**: Fixed action-adventure collection only catching 13 books via text search — switched to `multi_genre_query(["Action & Adventure", "Adventure", "Sea Adventures"])` (now returns 190 books)
- **Collections**: Removed dead `text_search_query()` helper function (no longer used by any collection)
- **Tests**: Updated schema version assertions from 5 to 6 and table count from 16 to 17 in test_auth.py, test_auth_api.py, and test_upgrade_safety.py (reflect migration 006 adding webauthn_credentials table)

## [6.6.2.4] - 2026-02-23

### Fixed

- **Auth**: Added `safeJsonParse()` to all 8 auth HTML pages — gracefully handles HTML error responses (500s, WAF blocks) instead of crashing with `Unexpected token '<'`
- **Auth**: Added missing `webauthn_credentials` table to schema.sql and migration 006 — passkey/security key registration was failing with `no such table` error
- **Auth**: Reordered WebAuthn response handling to check `response.ok` before parsing JSON, preventing parse errors on error responses

## [6.6.2.3] - 2026-02-23

### Fixed

- **Web UI**: Added cache-busting version params (`?v=X.Y.Z`) to all `<script>`, `<link>`, and CSS `@import` references across all 12 HTML files — prevents browsers from serving stale JS/CSS after deploys
- **Web UI**: Fixed user dropdown menu extending beyond left browser edge — changed `right: 0` to `left: 0` in `.user-dropdown` CSS
- **Web UI**: Added null guards to `escapeHtml()`, `selectAuthor()`, and `selectNarrator()` in library.js to prevent "null" text in filter/search inputs

## [6.6.2.2] - 2026-02-22

### Added

- **Uninstall**: Comprehensive `uninstall.sh` with dynamic discovery — finds and removes all traces (27 symlinks, 12 systemd units, configs, certs, runtime files, user/group) with `--keep-data`/`--delete-data`/`--dry-run`/`--force` options
- **Uninstall**: Group membership cleanup before `groupdel` to prevent PAM/SSH failures for other users

### Fixed

- **Install**: zsh reserved variable bugs — `local path=` corrupts `$PATH` (tied variable), `local status=` fails (read-only); renamed to `target_path`/`svc_state` across install.sh, upgrade.sh, migrate-api.sh
- **Install**: `show_detected_storage()` silent abort when directories don't exist yet — added fallback defaults
- **Docs**: Corrected VM snapshot revert procedure (discard overlay, don't commit into base)

## [6.6.2.1] - 2026-02-22

### Added

- **Upgrade**: `--force` flag for `upgrade.sh` to allow same-version reinstall

### Fixed

- **Docs**: Updated `paths-and-separation.md` to reflect actual production layout (`/opt/audiobooks`)

## [6.6.2] - 2026-02-22

### Added

- **Auth**: Magic link UX overhaul for non-technical users — admin invite defaults to magic link, auto-fill claim page from email URL params with auto-submit, inline "Send me a new link" form on expired verify page, improved login magic link sent state
- **UI**: Mobile responsive utilities — horizontal scroll tabs, iOS auto-zoom prevention, small phone (≤480px) and landscape orientation breakpoints

### Changed

- **UI**: Removed Audible Sync tab, section, and all related JS/CSS (replaced by per-user position tracking)
- **UI**: Utilities tabs reduced from 7 to 6 (Database, Conversion, Duplicates, Bulk Ops, Activity, System)
- **Dependencies**: Removed `audible` and `audible-cli` packages from requirements (Audible Sync removed)

### Fixed

- **Auth**: Edit Profile passkey switching — added `novalidate` on form, explicit button types to prevent browser validation errors
- **Auth**: Missing `import json` in auth.py WebAuthn registration handler (F821)
- **Auth**: Claim email URLs now include username and token params for auto-fill
- **UI**: Marquee "NEW" badge showing with no titles — fixed guard to check `data.books.length` instead of `data.count`
- **UI**: Marquee click-anywhere-to-dismiss removed (only dismiss button works now)
- **UI**: Edit Profile modal off-screen on small viewports — added `modal-small` class
- **CI**: Fixed `audible` vs `httpx` version conflict that broke CI tests and pip-audit

## [6.6.1.1] - 2026-02-22

### Added

- **Auth**: Magic link authentication as selectable auth method in claim flow — users choose TOTP, passkey, or magic link during account setup
- **Auth**: Profile auth method switching — users can switch between TOTP, passkey, and magic link from their profile settings
- **UI**: Auth method selector added to utilities.html invite modal (TOTP, Magic Link, Passkey) with contextual hints, defaulting to magic link

### Fixed

- **Build**: `test-report.md` and `audit-*.log` added to `.gitignore` (were being tracked)

## [6.6.1] - 2026-02-22

### Added

- **Security**: HTTP security headers on all API responses: `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Content-Security-Policy` (default-src 'self', media-src 'self' blob:), `Referrer-Policy: strict-origin-when-cross-origin`, `Permissions-Policy: camera=(), microphone=(), geolocation=()`
- **Security**: `Strict-Transport-Security` header (HSTS, 1-year, includeSubDomains) when HTTPS is enabled
- **Config**: `AUDIOBOOKS_HTTP_REDIRECT_ENABLED` variable added to `lib/audiobook-config.sh` defaults (default: true)
- **Tests**: `.coveragerc` added with 85% minimum coverage threshold

### Changed

- **CI**: Upgraded Python version in `ci.yml` from 3.11 to 3.14 to match project requirements
- **Security**: Session cookies hardened with `SESSION_COOKIE_SECURE=True`, `SESSION_COOKIE_HTTPONLY=True`, `SESSION_COOKIE_SAMESITE="Lax"`

### Fixed

- **Security**: Patched CVE-2025-43859 (h11 HTTP request smuggling) — upgraded h11 to 0.16.0, httpcore to 1.0.9, httpx to 0.28.1
- **Install**: `tmpfiles.conf` source filename corrected in `install.sh` and `upgrade.sh` (was using wrong path pattern, causing `/tmp/audiobook-staging` and `/tmp/audiobook-triggers` to not be recreated on reboot)
- **Security**: `NoNewPrivileges=yes` added to `audiobook-upgrade-helper.service` (was incorrectly set to `no`)
- **Manifest**: `install-manifest.json` updated to version 6.6.1, corrected port 8081 → 8080 for HTTP redirect, corrected `audiobook-mover` expected state from `inactive` to `active`
- **Docker**: `.dockerignore` glob patterns fixed (`__pycache__` → `**/__pycache__`, `*.py[cod]` → `**/*.py[cod]`) to exclude Python bytecode in all subdirectories
- **Tests**: `test_player_features_documented` decoupled from `test_audiobook` fixture (fixture was required but never used by the test body)

## [6.6.0] - 2026-02-22

### Changed

- **Scripts**: Eliminated script drift between repo and production — replaced 6 stale full copies in `/usr/local/bin/` with symlinks to canonical `/opt/audiobooks/scripts/` location
- **Scripts**: Added versioned wrapper scripts to `scripts/` directory (audiobook-api, audiobook-web, audiobook-scan, audiobook-import, audiobook-config, audiobook-user, audiobook-upgrade, audiobook-migrate) replacing inline generation
- **Deploy**: Added `refresh_bin_symlinks()` function and SCRIPT_ALIASES map to deploy.sh, upgrade.sh, install.sh, install-system.sh, and deploy-vm.sh for consistent symlink maintenance
- **Install**: Replaced inline wrapper script generation with shared symlink refresh pattern across all installation entry points

## [6.5.0.1] - 2026-02-22

### Changed

- **CLI Naming**: Standardized all CLI commands from plural `audiobooks-*` to singular `audiobook-*` across install scripts, systemd services, docs, and install-manifest
- **YAML**: Fixed 76 yamllint issues (document-start markers, truthy quoting, indentation, line-length wrapping) across all workflow and config YAML files
- **Markdown**: Fixed ~2,255 markdownlint issues (heading spacing, code block language specifiers, list formatting) across 40+ documentation files
- **Shell**: Applied shfmt formatting to scripts/purge-users.sh

## [6.5.0] - 2026-02-22

### Added

- **Release Workflow**: Two-phase release support (`--local` stage and `--promote` publish) for testing releases before publishing to GitHub

### Changed

- **Systemd**: Added restart limits to proxy service for boot race recovery
- **Systemd**: Added `RequiresMountsFor` data directory mount dependency to prevent boot race 502s
- **CSS**: Improved header flex-wrap and refined marquee neon styling
- **CSS**: Corrected viewport handling for layout consistency

### Fixed

- **Security**: Fixed log injection vulnerability in utilities_crud.py (integer cast sanitization)
- **Dependencies**: Added missing `audible-cli` to requirements.txt
- **Tests**: Backoffice integration tests gracefully skip when Audible is unconfigured
- **Systemd**: Corrected venv path in audiobook-api service file
- **Scripts**: Separation check no longer falsely flags legitimate production symlinks

## [6.4.0.1] - 2026-02-22

### Fixed

- **Scripts**: Separation check in `upgrade.sh` and `install.sh` falsely flagged legitimate production symlinks as dev contamination — `grep "$SCRIPT_DIR"` matched `/opt/audiobooks` paths when run from production; changed to check for `ClaudeCodeProjects` specifically
- **Scripts**: Fixed `install.sh` glob pattern from `audiobooks-*` to `audiobook-*` to match actual symlink names

## [6.4.0] - 2026-02-22

### Added

- **Guest Access**: Unauthenticated visitors can browse the library, search, and view book details without an account
- **Guest Gate**: Play/download buttons show a styled tooltip directing guests to sign in or request access
- **Magic Link Auth**: Email-based authentication as an alternative to TOTP — admin can invite users with magic link auth type
- **Magic Link Login**: Users with magic_link auth type receive sign-in links via email instead of entering TOTP codes
- **Auth Method Preference**: Users can switch between TOTP, passkey, and magic link authentication in their profile
- **Persistent Login**: Multi-layer session persistence (cookie + localStorage + IndexedDB) with "Stay logged in" option
- **Session Restore**: `POST /auth/session/restore` endpoint recovers sessions from client-side storage
- **Auth Status**: `GET /auth/status` public endpoint returns auth state for frontend guest/user detection
- **Upgrade Safety**: Pre-upgrade auth database backup and post-upgrade validation in `upgrade.sh`
- **Schema Migration v4→v5**: Adds `magic_link` auth type, `is_persistent` session flag, `preferred_auth_method` on access requests
- **Purge Script**: `scripts/purge-users.sh` — reusable script to delete users not in a keep list
- **Docker Tests**: 19 comprehensive Docker container tests (build, lifecycle, API, volumes, env, security)
- **Upgrade Safety Tests**: Migration integrity tests verifying tokens, sessions, and credentials survive schema upgrades

### Changed

- **Docker**: Upgraded base image from `python:3.11-slim` to `python:3.14-slim` (Debian Trixie, Python 3.14.3)
- **Docker**: Added `apt-get upgrade -y` and `pip install --upgrade pip` for security patching
- **Docker**: Created `requirements-docker.txt` excluding `audible` package (not needed in standalone container)
- **Auth Endpoints**: Read-only API endpoints (`/api/audiobooks`, `/api/collections`, etc.) now use `@guest_allowed` instead of `@auth_if_enabled`
- **Login UI**: Magic link users see email-based login flow instead of TOTP/passkey forms
- **Admin Invite**: Invite modal includes auth method selector (TOTP, Magic Link, Passkey)

### Fixed

- **Test**: Fixed `test_generate_backup_code_format` — `isupper()` returns `False` for all-digit strings, changed to `part == part.upper()`
- **Docker**: Increased health check timeout for slower build environments
- **Docker**: Fixed entrypoint bind address for container networking

## [6.3.0] - 2026-02-21

### Added

- **Per-User State**: New auth database tables for listening history, download tracking, and user preferences (migration `004_per_user_state.sql`)
- **API**: New `/api/user/history` endpoint — per-user listening history with pagination and date filters
- **API**: New `/api/user/downloads` endpoint — per-user download history with pagination
- **API**: New `/api/user/downloads/<id>/complete` endpoint — record download completion
- **API**: New `/api/user/library` endpoint — personalized library view with progress bars and recently listened
- **API**: New `/api/user/new-books` endpoint — books added since user's last visit
- **API**: New `/api/user/new-books/dismiss` endpoint — mark new books as seen
- **API**: New `/api/admin/activity` endpoint — admin audit log with filtering by user, type, and date range
- **API**: New `/api/admin/activity/stats` endpoint — aggregate activity statistics (listens, downloads, active users, top content)
- **API**: New `/api/genres` endpoint — list all genres with book counts
- **API**: New `PUT /api/audiobooks/<id>/genres` endpoint — set genres for a single audiobook
- **API**: New `POST /api/audiobooks/bulk-genres` endpoint — add/remove genres across multiple audiobooks
- **UI**: My Library tab with progress bars, listening history, and recently-listened section
- **UI**: Art Deco neon new-books marquee highlighting recently added audiobooks
- **UI**: About The Library page with credits, third-party attributions, and dynamic version display
- **UI**: Activity audit section in Back Office with stats cards, top-listened/downloaded lists, filterable activity log, and pagination
- **UI**: Genre management in Back Office Bulk Ops — genre picker with add/remove modes and new genre creation
- **UI**: JavaScript fetch/blob download with completion tracking (replaces raw anchor downloads)
- **Docs**: Help page updated with sections for My Library, progress tracking, downloads, and new books
- **Docs**: Tutorial updated with steps for new per-user features
- **Tests**: Multi-user integration tests and auth-disabled fallback tests
- **Tests**: Per-user state schema and model tests
- **Tests**: About page, activity audit UI, genre management, help update tests

### Changed

- **Position Sync**: Removed Audible cloud sync dependency — position tracking is now fully local and per-user
- **Position Sync**: Positions stored in encrypted auth database (SQLCipher) instead of main library database
- **Docs**: Rewrote `docs/POSITION_SYNC.md` for per-user local-only system
- **Docs**: Updated `docs/ARCHITECTURE.md` with new tables, blueprints, and endpoint documentation

### Fixed

- **UI**: About page version display parsed raw JSON text instead of extracting version field (`r.text()` → `r.json().version`)

## [6.2.0.1] - 2026-02-20

### Fixed

- **UI**: Header title now visually centered using 3-column flex layout (replaced absolute positioning that caused off-center title with asymmetric nav content)

## [6.2.0] - 2026-02-20

### Added

- **Health**: New unauthenticated `/api/system/health` endpoint for monitoring (returns status, version, database connectivity)
- **UI**: Help system with 11-section user guide and interactive 11-step spotlight tutorial
- **Tests**: 50 new tests for health endpoint, proxy headers, help page, tutorial, header layout

### Changed

- **Security**: FLASK_DEBUG default changed from `true` to `false`
- **Security**: USE_WAITRESS default changed from `false` to `true` (production-safe)
- **Security**: Added `Access-Control-Allow-Credentials` header when CORS origin is specific
- **Security**: Added `@admin_or_localhost` decorator to `/api/system/upgrade/check`
- **Security**: Added hop-by-hop header filtering in proxy responses
- **Infrastructure**: systemd service ExecStart wrapper names aligned with installed scripts
- **Infrastructure**: Dockerfile HEALTHCHECK uses `/api/system/health` instead of data endpoint
- **Infrastructure**: HTTP redirect port corrected (8081 → 8080 to match audiobook-config.sh)
- **Quality**: Shell formatting (shfmt) applied to 45 scripts
- **Quality**: Python formatting (ruff format) applied to all backend code
- **Quality**: YAML lint fixes in CI workflows

### Fixed

- **UI**: Back Office button no longer visible to non-admin users (CSS `display:flex` was overriding `hidden` attribute)
- **UI**: Header restructured with balanced left/right navigation
- **Database**: Added `try/finally` to `get_hash_stats` and `get_duplicates` for connection cleanup
- **Paths**: Eliminated remaining hardcoded data-storage paths in duplicates.py, hashing.py, and scripts — all now use `AUDIOBOOKS_DATA`
- **Docker**: docker-compose.yml image name corrected (`audiobook-toolkit` → `audiobook-manager`)
- **Docker**: Added comprehensive `.dockerignore` entries for dev artifacts
- **Docs**: Added `/api/system/health` to README API table and ARCHITECTURE health checks
- **Docs**: Updated AUTH_RUNBOOK health check script to use `/api/system/health`
- **Branding**: Corrected `greogory` → `TheBoscoClub` in Dockerfile and systemd targets

## [6.1.3] - 2026-02-19

### Fixed

- **Auth**: Rewrite invite flow — invitations no longer pre-create users, eliminating "credentials already claimed" and method selection loop bugs during claim
- **Auth**: TOTP and WebAuthn claim endpoints now read invite metadata for admin-set download permissions
- **Auth**: Delete user now cascade-deletes associated access requests, preventing orphaned records
- **Auth**: Invite endpoint replaces stale access requests instead of blocking with "already exists" error
- **Admin**: Download toggle button now calls correct API endpoint (`/toggle-download` POST instead of non-existent `/permissions` PUT)
- **Scan**: Library rescan progress meter now shows real-time updates in web UI (was stuck at 5% due to ANSI escape codes in scanner output breaking regex parser)

## [6.1.2.1] - 2026-02-18

### Added

- **Admin**: Invite User button in user administration page for pre-registering and approving new users with claim token workflow

## [6.1.2] - 2026-02-18

### Fixed

- **Auth**: First-user registration returned backup codes as formatted string instead of JSON array, causing JavaScript TypeError displayed as "Connection error"
- **Auth**: Added clipboard copy button for TOTP backup codes on registration page
- **Proxy**: HTTP error handler now forwards Flask's original response body instead of generic error message
- **Upgrade**: Removed data directories (e.g. `/srv/audiobooks`) from installed app detection candidates — only actual app installation paths are checked
- **System**: Removed development-specific paths from project discovery endpoint, keeping only `AUDIOBOOKS_PROJECT_DIR` env var and generic fallbacks

## [6.1.1] - 2026-02-18

### Fixed

- **Scripts**: Comprehensive bash-to-zsh compatibility fixes across all shell scripts
  - Convert `read -p` bash-isms to zsh `read "?prompt"` syntax
  - Convert `${var,,}` bash lowercase to zsh `${(L)var}` syntax
  - Fix associative array iteration, string manipulation, and other bash-specific patterns
- **CI**: Track `library/auth/schema.sql` in git (was excluded by `*.sql` gitignore rule, breaking CI auth tests)
- **CI**: Add `# noqa: E402` to test files with `sys.path.insert()` before imports (fixes ruff linting in CI)

## [6.1.0] - 2026-02-18

### Added

- **UI**: Comprehensive responsive design for mobile, desktop, portrait, landscape, and zoom/pinch scenarios
  - New `responsive.css` (425 lines, 6 media queries) with safe area insets, touch-aware interactions, landscape compaction, tablet/small phone layouts, fluid scaling, and reduced motion support
  - `viewport-fit=cover` on all HTML pages for notched device support
  - Touch targets minimum 44px (Apple HIG), `touch-action: manipulation` to eliminate 300ms tap delay
  - `@media (prefers-reduced-motion: reduce)` accessibility support
  - `clamp()` fluid typography and spacing for smooth desktop resize

### Changed

- **UI**: Header navigation converts to flex column layout at 768px breakpoint (fixes overlap with title)
- **UI**: Audio player compacts in landscape mobile orientation (max-height: 500px)
- **CI**: GitHub Actions release workflow installs zsh on runner for script compatibility
- **CI**: Fixed GHCR package permissions for Docker image push

### Fixed

- **Install**: `install.sh` separation check uses dynamic `$SCRIPT_DIR` instead of hardcoded path pattern
- **Install**: `upgrade.sh` separation check uses dynamic `$SCRIPT_DIR` instead of hardcoded path pattern
- **Code**: Removed unused `PilImage` import from `library/auth/totp.py`

## [6.0.0] - 2026-02-18

### Added

- **Security**: Dual-mode security architecture — `admin_or_localhost` decorator adapts endpoint protection based on deployment mode
  - `AUTH_ENABLED=true` (remote): Admin endpoints require authenticated admin user
  - `AUTH_ENABLED=false` (standalone): Admin endpoints restricted to localhost only
  - Admin endpoints are **never** wide-open regardless of mode
- **Install**: System installer (`install-system.sh`) now creates dedicated `audiobooks` service account (group + user with nologin shell)
- **Install**: Auth encryption key auto-generated during system install (64 hex chars, mode 0600, owned by audiobooks user)
- **Install**: Database auto-initialized from `schema.sql` during all install modes (system, user, unified)
- **Install**: Python virtual environment validated functionally (`python --version`) — detects broken symlinks from rsync copies
- **Install**: Python dependencies installed from `requirements.txt` during install (not just Flask)
- **Install**: systemd services configured with `User=audiobooks`, `Group=audiobooks`, `WorkingDirectory`
- **Config**: Remote access configuration variables added to `audiobooks.conf.example`: `AUDIOBOOKS_HOSTNAME`, `BASE_URL`, `CORS_ORIGIN`, `WEBAUTHN_RP_ID`, `WEBAUTHN_RP_NAME`, `WEBAUTHN_ORIGIN`
- **Config**: Email/SMTP configuration section added: `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`, `SMTP_PASS`, `SMTP_FROM`, `ADMIN_EMAIL`
- **Testing**: `vm-test-manifest.json` added for `/test` Phase V integration
- **Rules**: Project-specific `.claude/rules/` files: `audio-metadata.md`, `paths-and-separation.md`, `testing.md`

### Changed

- **BREAKING**: All 27 shell scripts converted from `#!/bin/bash` to `#!/usr/bin/env zsh` (reverted back to bash in 6.6.5.1)
- **Security**: 9 admin endpoints in `utilities_system.py` now use `@admin_or_localhost` instead of `@localhost_only`
- **API**: CORS origin defaults to `*` (permissive, safe for standalone) — configurable via `CORS_ORIGIN` env var for remote deployments
- **API**: `BASE_URL` auto-detected from request headers — no hardcoded domain defaults
- **API**: Email configuration (`_get_email_config()`) uses agnostic defaults — no hardcoded domain references
- **Proxy**: `proxy_server.py` forwards `X-Forwarded-For`, `X-Forwarded-Proto`, `X-Real-IP`, and `Host` headers from upstream reverse proxies
- **Proxy**: CORS locked to configurable `CORS_ORIGIN` value in proxy responses
- **Config**: `audiobooks.conf.example` reorganized with Remote Access and Email/SMTP sections
- **CI**: Removed `.github/workflows/ci.yml` (was using Python 3.11, incompatible with current Python 3.14 stack)

### Fixed

- **Install**: Wrapper scripts reference `api_server.py` (not stale `api.py`)
- **Install**: Auth key generated as 64 hex chars (`xxd -p | tr -d '\n'`), matching code validation — was base64 (~44 chars)
- **Install**: Auth key permissions set to `audiobooks:audiobooks 0600` — was `root:audiobooks 0640`
- **Install**: Correct pip package name `webauthn` (not `py-webauthn`)
- **Testing**: Integration tests now read the VM target from env vars (`VM_HOST`, `VM_NAME`); stale hardcoded VM name removed from `pytest.ini` and docstrings
- **Deps**: `pillow` 12.1.0 → 12.1.1 (GHSA-cfh3-3jmp-rvhc, OOB write on PSD)
- **Deps**: `cryptography` floor raised to ≥46.0.5 (GHSA-r6ph-v2qm-q3c2, subgroup attack)

## [5.0.2] - 2026-02-06

### Added

- **Testing**: VM_TESTS environment variable for proper WebAuthn origin selection in integration tests
- **JS**: Optional onCancel callback for showConfirmModal to support async confirm dialogs

### Changed

- **Testing**: Updated the reference test VM used during integration runs (details live in the tester's local env, not the repo)
- **Deploy**: Add library/scripts/ and library/common.py to VM deployment sync

### Fixed

- **API**: Use sys.executable instead of hardcoded "python3" in subprocess calls for venv compatibility
- **API**: Prevent duplicate access request errors with has_any_request() check
- **Scripts**: Initialize bash array to avoid unbound variable error with set -u
- **Scripts**: Fix shellcheck warnings in download-new-audiobooks (SC2188, SC2038, SC2086)
- **Deploy**: Correct venv path from /opt/audiobooks/library/venv to /opt/audiobooks/venv
- **Deploy**: Add /opt/audiobooks/library/data to systemd ReadWritePaths
- **Tests**: Fix WebAuthn origin mismatch for VM tests (port 8443 vs 9090)
- **Tests**: Fix SSH cleanup command venv path in auth integration tests

### Security

- **CI**: Add explicit permissions blocks to all GitHub Actions workflow jobs

## [5.0.1.1] - 2026-02-01

### Removed

- **Periodicals**: Remove all remaining periodicals code, systemd services, sync scripts, and install manifest entries (feature was removed in v4.0.3 but artifacts remained)
- **Periodicals**: Clean up "periodicals" and "Reading Room" references in code comments across audiobooks.py, schema.sql, metadata_utils.py, populate_asins.py

### Fixed

- **Systemd**: Fix API service boot failures caused by `ProtectSystem=strict` resolving symlinked data paths to an unmounted target — use the real mount path and explicit `After=` mount ordering so the unit waits for the data filesystem
- **Systemd**: Fix HTTPS proxy permanently failing on boot due to cascade dependency failure from API service
- **Systemd**: Fix stale symlinks with wrong "audiobooks-" prefix (should be "audiobook-") for shutdown-saver and upgrade-helper units
- **Systemd**: Update ExecStartPre port checks from lsof to ss (iproute2, always available)

## [5.0.1] - 2026-01-30

### Fixed

- **Proxy**: HTTPS reverse proxy now routes `/auth/*` endpoints to Flask backend (was only proxying `/api/*` and `/covers/*`, causing auth endpoints to return 405)
- **Proxy**: Forward `Cookie` header through reverse proxy for session-based authentication
- **Docs**: Updated all project documentation for v5.0.0 authentication release

## [5.0.0] - 2026-01-29

### Added

- **Authentication**: Multi-user authentication system with three auth methods:
  - **TOTP** (authenticator app) - time-based one-time passwords via Authy, Google Authenticator, etc.
  - **Passkey** (platform authenticator) - biometrics, phone, password manager (Bitwarden, 1Password)
  - **FIDO2** (hardware security key) - YubiKey, Titan Security Key, etc.
- **Authentication**: Encrypted auth database using SQLCipher (AES-256 at rest)
- **Authentication**: Admin approval flow for new user registrations with claim token system
- **Authentication**: Backup code recovery (8 single-use codes per user)
- **Authentication**: Session management with secure HTTP-only cookies
- **Authentication**: Per-user playback position tracking
- **Authentication**: WebAuthn/FIDO2 with dynamic origin detection from deployment config
- **Web UI**: Login page with auth-method-aware form (TOTP code input vs WebAuthn tap prompt)
- **Web UI**: Claim page for new users to set up credentials after admin approval
- **Web UI**: Admin panel for user management (approve/deny requests, edit users, view sessions)
- **Web UI**: Contact page and notification system
- **API**: Auth-gated endpoints with conditional decorators (bypass when AUTH_ENABLED=false)
- **API**: Download endpoint for offline audiobook listening
- **Server**: HTTPS reverse proxy with TLS 1.2+ and HTTP-to-HTTPS redirect
- **Infrastructure**: VM deployment script for remote testing
- **Infrastructure**: Caddy-based development server configuration

### Changed

- **BREAKING**: All API endpoints now require authentication when AUTH_ENABLED=true
- **BREAKING**: Web UI redirects to login page for unauthenticated users
- Passkey registration no longer restricts to platform authenticators (allows phone, password manager, hardware key)
- WebAuthn origin and RP ID auto-derived from AUDIOBOOKS_HOSTNAME, WEB_PORT, and HTTPS settings
- Token generation uses alphanumeric-only alphabet to avoid dash ambiguity in formatted tokens

### Fixed

- WebAuthn registration parsing uses py-webauthn 2.7.0 helper functions (not Pydantic model methods)
- NoneType.strip() crash on nullable recovery_email/recovery_phone fields
- WebAuthn JS API paths corrected from /api/auth/ to /auth/
- Backup codes returned as array (not formatted ASCII string) for frontend .forEach() compatibility
- WebAuthn claim flow creates session for auto-login (matching TOTP behavior)
- Hostname detection treats .localdomain and single-label hostnames as localhost for RP ID

## [4.1.2] - 2026-01-22

### Added

- **Web UI**: "Check for Updates" button in Utilities page for dry-run upgrade preview
  - Shows verbose output of what would happen without making changes
  - Displays current vs available version comparison
  - Reports result of multi-installation detection

### Fixed

- **Upgrade**: Fixed `--from-github` and `--from-project` options not upgrading the correct installation
  - `find_installed_dir()` now prioritizes system paths (`/opt/audiobooks`) over custom data locations
  - Adds warning when multiple installations are found, showing versions of each
  - Tells user to use `--target` if auto-selected location isn't correct

## [4.1.1] - 2026-01-20

### Fixed

- **Security**: Fixed insecure temporary file creation in ASIN population subprocess (CodeQL alert #187)
  - Changed `tempfile.mktemp()` to `tempfile.mkstemp()` in `maintenance.py`
  - Prevents TOCTOU (time-of-check-time-of-use) race condition vulnerability
  - The atomically-created file descriptor is immediately closed so the subprocess can write to it

## [4.1.0] - 2026-01-20

### Added

- **Player**: Media Session API integration for OS-level media controls:
  - Lock screen playback controls (play/pause, seek forward/back, skip)
  - Notification center media controls
  - Track metadata display (title, author, narrator, cover art)
  - Progress bar with seek support
- **Player**: Live Audible position sync during local playback:
  - Automatically syncs position with Audible every 5 minutes while playing
  - Uses "furthest ahead wins" logic to preserve furthest progress
  - Graceful handling when Audible service is unavailable
  - Only syncs books with ASIN (Audible-sourced audiobooks)

## [4.0.5] - 2026-01-20

### Fixed

- **Security**: Addressed 26 CodeQL alerts with TLS hardening and documentation:
  - Enforce TLS 1.2 minimum version in HTTPS server (was allowing older versions)
  - Replace stack trace exposure with generic error message in bulk delete API
  - Added CodeQL suppression comments for validated false positives (SQL injection with allowlists, path injection with validation, SSRF with localhost-only access, XSS with escapeHtml sanitization)

## [4.0.4] - 2026-01-20

### Fixed

- **Systemd**: Fixed API service failing at boot with NAMESPACE error on HDD/NAS storage. Added `AUDIOBOOKS_DATA` to `RequiresMountsFor` so systemd waits for the data mount before setting up the security namespace. Previously only waited for `/opt/audiobooks`.
- **Auth**: Fixed timestamp format mismatch in session cleanup causing incorrect stale session deletion. SQLite uses space separator (`YYYY-MM-DD HH:MM:SS`) while Python's `isoformat()` uses `T` separator, causing string comparison failures.

### Added

- **Documentation**: Added "HDD and Network Storage Considerations" section to README explaining how to configure `RequiresMountsFor` for slow mounts (HDDs, NAS, NFS, CIFS)

## [4.0.3] - 2026-01-18

### Fixed

- **API**: All async operations (Audible download, library import, rescan) now stream real-time progress with detailed item counts, percentages, and status updates
- **Docker**: Synced Dockerfile `ARG APP_VERSION` default to match VERSION file (4.0.2 → 4.0.3)
- **Code Quality**: Removed unused imports and marked unused regex patterns in test and library code

## [4.0.2] - 2026-01-18

### Fixed

- **API**: Fixed library rescan progress reporting to properly capture scanner output. Scanner uses carriage returns (`\r`) for in-place progress updates, but the API was only reading newline-terminated lines. Now reads character-by-character to capture both `\r` and `\n` delimited output.
- **Scripts**: Fixed duplicate entries in `source_checksums.idx`. The `generate_source_checksum()` function now checks if a filepath already exists before appending, preventing the same file from being indexed multiple times.
- **Systemd**: Fixed "Read-only file system" error when rebuilding conversion queue. Added `AUDIOBOOKS_DATA` path to `ReadWritePaths` in `audiobook-api.service` since `ProtectSystem=strict` was blocking write access to the index directory.

## [4.0.1] - 2026-01-17

### Fixed

- **API**: Library rescan now streams real-time progress updates to the web UI. Previously showed "Starting scanner..." for the entire scan duration; now shows actual progress with file counts and percentages.
- **Security**: Patched CVE-2025-43859 (h11 HTTP request smuggling) by upgrading to h11 0.16.0
- **Security**: Patched CVE-2026-23490 (pyasn1 parsing issue) by upgrading to pyasn1 0.6.2
- **Security**: Added CodeQL suppression comments for validated false positives in path handling and log sanitization code

## [4.0.0.2] - 2026-01-17

### Fixed

- **CI**: Fixed Docker workflow to support 4-digit tweak versions (X.Y.Z.W). The `docker/metadata-action` semver pattern doesn't handle 4-segment versions, so switched to raw tag extraction.

## [4.0.0.1] - 2026-01-17

### Fixed

- **Documentation**: Corrected migration path in CHANGELOG.md - was `migrations/010_drop_periodicals.sql`, now correctly shows `library/backend/migrations/010_drop_periodicals.sql`

## [4.0.0] - 2026-01-17

### Removed

- **BREAKING: Periodicals Feature Extracted**: The entire "Reading Room" periodicals subsystem has been removed from the main codebase
  - Removed `library/backend/api_modular/periodicals.py` - Flask Blueprint (~1,345 lines)
  - Removed `library/tests/test_periodicals.py` - Test suite (~1,231 lines)
  - Removed `library/web-v2/periodicals.html` - Reading Room UI (~1,079 lines)
  - Removed `library/web-v2/css/periodicals.css` - CSS module (~1,405 lines)
  - Removed `systemd/audiobook-periodicals-sync.service` - Systemd service
  - Removed `systemd/audiobook-periodicals-sync.timer` - Systemd timer
  - Removed `scripts/sync-periodicals-index` - Sync script (~391 lines)
  - Removed `docs/PERIODICALS.md` - Feature documentation
  - Total: ~5,700 lines removed

### Changed

- **Database Migration**: Added `010_drop_periodicals.sql` to clean up periodicals tables
  - Drops `periodicals`, `periodicals_sync_status`, `periodicals_playback_history` tables
  - Drops related views and triggers
  - Note: `content_type` column in `audiobooks` table is retained
- **Download Script**: Removed podcast episode detection logic from `download-new-audiobooks`
- **Status Script**: Removed periodicals timer from `audiobook-status` service checks
- **Web UI**: Removed "Reading Room" navigation link from main library header
- **Documentation**: Updated README.md and ARCHITECTURE.md to remove periodicals references

### Migration Notes

- **Before upgrading**: Disable periodicals services

  ```bash
  sudo systemctl stop audiobook-periodicals-sync.timer
  sudo systemctl disable audiobook-periodicals-sync.timer
  ```

- **After upgrading**: Run the cleanup migration

  ```bash
  sqlite3 /path/to/audiobooks.db < /opt/audiobooks/library/backend/migrations/010_drop_periodicals.sql
  ```

- **To restore periodicals**: Use tag `v3.11.2-with-periodicals` or branch `feature/periodicals-rnd`

## [3.11.2] - 2026-01-17

### Added

- **Podcast Episode Download & Conversion**: Full support for downloading and converting podcast episodes from Audible
  - `download-new-audiobooks`: Detects podcast episodes via database, uses `--resolve-podcasts` flag for proper MP3 download
  - `convert-audiobooks-opus-parallel`: Handles MP3-to-Opus conversion for podcasts (no DRM, simple ffmpeg transcode)
  - `build-conversion-queue`: Now includes `.mp3` files in source/converted indexing
- **Periodicals Orphan Detection**: Find and delete episodes whose parent series no longer exists
  - `GET /api/v1/periodicals/orphans`: List orphaned episodes
  - `DELETE /api/v1/periodicals/orphans`: Expunge all orphaned episodes (files + database)
  - UI button "🔍 Find Orphans" in periodicals header with modal display

### Fixed

- **Periodicals SSE**: Fixed Flask request context issue in SSE generator by capturing `g.db_path` before generator starts
- **Security - SQL Injection**: Added table name whitelist (`ALLOWED_LOOKUP_TABLES`) in scanner modules to prevent SQL injection via genre/era/topic lookups
- **Security - Log Injection**: Converted 4 files to use `%s` formatting instead of f-strings in log calls (`periodicals.py`, `add_new_audiobooks.py`, `position_sync.py`, `import_single.py`)
- **Security - XSS**: Changed `innerHTML` to `textContent` for user-controlled content in `library.js`
- **Build Queue**: Fixed `build-conversion-queue` to only process AAX/AAXC files, not MP3 podcasts (which don't need DRM removal)
- **Lint**: Added missing `# noqa: E402` comment for module-level import in `test_metadata_consistency.py`

## [3.11.1] - 2026-01-14

### Fixed

- **Deploy Script**: Fixed `deploy.sh` to include root-level management scripts (`upgrade.sh`, `migrate-api.sh`) that were being silently skipped during deployment. These scripts live in the project root but need to be copied to `$target/scripts/` for the `audiobook-upgrade` wrapper to function.

## [3.11.0] - 2026-01-14

### Added

- **Periodicals Sorting**: Reading Room now supports multiple sort options:
  - By title (A-Z, Z-A)
  - By release date (newest/oldest first)
  - By subscription status (subscribed first)
  - By download status (downloaded first)
- **Whispersync Position Sync**: Periodicals now support Audible position synchronization
  - Individual episode sync via `/api/periodicals/<asin>/sync-position`
  - Batch sync for all episodes via `/api/periodicals/sync-all-positions`
  - Real-time progress via SSE endpoint
- **Auto-Download for Subscribed Podcasts**: Automatically queue downloads for new episodes of subscribed series
- **Podcast Expungement**: Complete removal of unsubscribed podcast content including:
  - Audio files, covers, chapter data
  - Database entries with cascade to episodes
  - Index file cleanup
- **ASIN Sync**: Periodicals table now syncs `is_downloaded` status when audiobooks are imported

### Changed

- **Database Path Handling**: Clarified and fixed database path configuration across the codebase
- **Index Rebuilds**: Prevented destructive index rebuilds, added database sync protection

### Fixed

- **Test Schema**: Made periodicals sync conditional to prevent test failures
- **Duplicates Test**: Fixed path validation assertion for out-of-bounds paths
- **SSE Headers**: Removed hop-by-hop `Connection` header for PEP 3333 compliance
- **API Test Expectations**: Added 503 status for unavailable Audible, 400 for missing VERSION
- **Unused Code**: Removed unused `EXPUNGEABLE_TYPES` variable
- **CodeQL Alerts**: Resolved security and lint issues from static analysis

## [3.10.1] - 2026-01-14

### Added

- **Architecture Documentation**: Comprehensive update to ARCHITECTURE.md with 4 new sections:
  - Scanner Module Architecture (data pipeline flow diagram)
  - API Module Architecture (utilities_ops submodules documentation)
  - Systemd Services Reference (complete service inventory)
  - Scripts Reference (21 scripts organized by category)

### Changed

- **Periodicals Sync**: Enhanced parent/child hierarchy support for podcast episodes
  - Sync script now properly tracks episode parent ASINs
  - Improved episode metadata extraction from Audible API

### Fixed

- **Hardcoded Paths**: Fixed 2 hardcoded paths in shell scripts:
  - `move-staged-audiobooks`: Changed `/opt/audiobooks/library/scanner/import_single.py` to `${AUDIOBOOKS_HOME}/...`
  - `sync-periodicals-index`: Changed `/opt/audiobooks/library/backend/migrations/006_periodicals.sql` to `${AUDIOBOOKS_HOME}/...`
- **Systemd Inline Comments**: Removed invalid inline comments from 6 systemd service files (systemd doesn't support inline comments)
- **Test Config**: Updated hardcoded path tests to properly handle systemd files and shell variable defaults

## [3.10.0] - 2026-01-14

### Changed

- **BREAKING: Naming Convention Standardization**: All service names, CLI commands, and config files
  now use singular "audiobook-" prefix instead of plural "audiobooks-" to align with project name
  "audiobook-manager"
  - Renamed `lib/audiobooks-config.sh` → `lib/audiobook-config.sh`
  - Renamed all systemd units: `audiobooks-*` → `audiobook-*`
  - Updated all script references to new config file name
- **Status Script Enhancement**: `audiobook-status` now displays services and timers in separate sections

### Fixed

- **Unused Imports**: Removed 45 unused imports across codebase via ruff auto-fix
- **Test Schema Handling**: Marked schema-dependent tests as xfail pending migration 007
  (source_asin column, content_type column, indexes, FTS triggers)
- **Documentation Dates**: Updated last-modified dates in ARCHITECTURE.md and POSITION_SYNC.md

### Migration Notes

After upgrading, run these commands to migrate systemd services:

```bash
# Stop old services
sudo systemctl stop audiobooks-api audiobooks-converter audiobooks-mover audiobooks-proxy audiobooks-redirect

# Disable old services
sudo systemctl disable audiobooks-api audiobooks-converter audiobooks-mover audiobooks-proxy audiobooks-redirect

# Remove old service files
sudo rm /etc/systemd/system/audiobooks-*.service /etc/systemd/system/audiobooks-*.timer /etc/systemd/system/audiobooks.target

# Run upgrade script
sudo /opt/audiobooks/upgrade.sh
```

## [3.9.8] - 2026-01-14

### Changed

- **Major Refactoring**: Split monolithic `utilities_ops.py` (994 lines) into modular package
  - `utilities_ops/audible.py` - Audible API operations (download, metadata sync)
  - `utilities_ops/hashing.py` - Hash generation operations
  - `utilities_ops/library.py` - Library content management
  - `utilities_ops/maintenance.py` - Database and index maintenance
  - `utilities_ops/status.py` - Status endpoint operations
- **Shared Utilities**: Extract common code to `library/common.py` (replacing `library/utils.py`)
- **Test Coverage**: Added 27 new test files, coverage increased from 77% to 85%
  - New test files for all API modules (audiobooks, duplicates, supplements, position_sync)
  - New test files for utilities_ops submodules
  - Extended test coverage for edge cases and error handling

### Fixed

- **Unused Imports**: Removed `TextIO` from utilities_conversion.py, `Path` from utilities_ops/library.py
- **Incorrect Default**: Fixed AUDIOBOOKS_DATA default in audible.py from `/var/lib/audiobooks` to `/srv/audiobooks`
- **Example Config**: Added missing PARALLEL_JOBS, DATA_DIR, and INDEX variables to audiobooks.conf.example
- **Documentation**: Updated api_modular/README.md to remove obsolete utilities_ops.py references

### Security

- **CVE-2025-43859 Documentation**: Documented h11 vulnerability as blocked by audible 0.8.2 dependency chain
  (audible pins httpx<0.24.0 which requires h11<0.15). Monitor for audible updates.

## [3.9.7.1] - 2026-01-13

### Fixed (Audit Fixes)

- **PIL Rebuild for Python 3.14**: Rebuilt Pillow wheel in virtual environment to fix compatibility
  with Python 3.14 (CachyOS rolling release). PIL was compiled against older Python, causing
  import failures during audiobook cover processing.
- **flask-cors Removal**: Removed deprecated flask-cors from `install.sh` and `install-user.sh`.
  CORS has been handled natively since v3.2.0; the pip install was a no-op that could fail on
  systems without the package available.
- **systemd ConditionPathExists**: Fixed incorrect `ConditionPathExists` paths in multiple
  systemd service files that referenced non-existent queue/trigger files, causing services
  to skip activation silently.

## [3.9.7] - 2026-01-13

### Fixed

- **Upgrade Script Path Bug**: Fixed `upgrade-helper-process` referencing wrong path
  - Was: `/opt/audiobooks/upgrade.sh` (root level, doesn't exist)
  - Now: `/opt/audiobooks/scripts/upgrade.sh` (correct location)
  - This broke the web UI upgrade button and `audiobook-upgrade` command
- **Duplicate Finder Endpoint**: Fixed JavaScript calling non-existent API endpoint
  - Was: `/api/duplicates/by-hash` (doesn't exist)
  - Now: `/api/duplicates` (correct endpoint)
  - This silently broke "Find Duplicates" for hash-based detection in Back Office
- **Upgrade Script Sync**: Added root-level management scripts to `do_upgrade()` sync
  - `upgrade.sh` and `migrate-api.sh` now properly sync from project root to `target/scripts/`
  - Previously these were only installed by `install.sh`, not synced during upgrades

## [3.9.6] - 2026-01-13

### Security

- **CVE-2025-43859**: Fix HTTP request smuggling vulnerability by upgrading h11 to >=0.16.0
- **TLS 1.2 Minimum**: Enforce TLS 1.2 as minimum protocol version in proxy_server.py
  - Prevents downgrade attacks to SSLv3, TLS 1.0, or TLS 1.1
- **SSRF Protection**: Add path validation in proxy_server.py to prevent SSRF attacks
  - Only allows `/api/` and `/covers/` paths to be proxied
  - Blocks attempts to access internal services via crafted URLs
- **Stack Trace Exposure**: Replace 12 instances of raw exception messages in API responses
  with generic error messages; full tracebacks now logged server-side only

### Fixed

- **CodeQL Remediation**: Fix 30 code scanning alerts across the codebase
  - Add missing `from typing import Any` import in duplicates.py
  - Fix import order in utilities_ops.py (E402)
  - Document 7 intentional empty exception handlers
  - Fix mixed return statements in generate_hashes.py
  - Remove unused variable in audiobooks.py
  - Add `__all__` exports in scan_audiobooks.py for re-exported symbols
- **Index Corruption Bug**: Fixed `generate_library_checksum()` in `move-staged-audiobooks`
  that caused phantom duplicates in the library checksum index
  - Bug: Script appended entries without checking if filepath already existed
  - Result: Same file could appear 8+ times in index after reprocessing
  - Fix: Now removes existing entry before appending (idempotent operation)

### Changed

- Upgrade httpx to 0.28.1 and httpcore to 1.0.9 (required for h11 CVE fix)

## [3.9.5.1] - 2026-01-13

### Added

- Multi-segment version badges in README with hierarchical color scheme
- Version history table showing release progression

## [3.9.5] - (Previous)

### Fixed (rolled back from 3.9.7)

- **CRITICAL: Parallelism Restored**: Fixed 7 variable expansion bugs in `build-conversion-queue`
  that completely broke parallel conversions (was running 1 at a time instead of 12)
  - Bug: `: > "queue_file"` (literal string) instead of `: > "$queue_file"` (variable)
  - Introduced by incomplete shellcheck SC2188 fix in fd686b9
  - Affected functions: `build_converted_asin_index`, `build_source_asin_index`,
    `build_converted_index`, `load_checksum_duplicates`, `build_queue`
- **Progress Tracking**: Fixed conversion progress showing 0% for all jobs
  - Changed from `read_bytes` to `rchar` in `/proc/PID/io` parsing
  - `read_bytes` only counts actual disk I/O; `rchar` includes cached reads
  - FFmpeg typically reads from kernel cache, so `read_bytes` was always 0
- **UI Safety**: Removed `audiobook-api` and `audiobook-proxy` from web UI service controls
  - These are core infrastructure services that should not be stoppable via UI
  - Prevents accidental self-destruction of the running application

## [3.9.7] - 2026-01-11 *(rolled back)*

> **Note**: This release was rolled back due to critical bugs in the queue builder
> that broke parallel conversions. The fixes below are valid but were released
> alongside unfixed bugs from 3.9.6. See [Unreleased] for the complete fixes.

### Fixed

- **Database Connection Leaks**: Fixed 6 connection leaks in `position_sync.py`
  - All API endpoints now properly close database connections via try/finally blocks
  - Affected routes: `get_position`, `update_position`, `sync_position`, `sync_all_positions`, `list_syncable`, `get_position_history`
- **Version Sync**: Synchronized version across all files (Dockerfile, install-manifest.json, documentation)
- **Database Path**: Corrected database path in install-manifest.json and documentation
  - Changed from `/var/lib/audiobooks/audiobooks.db` to `/var/lib/audiobooks/db/audiobooks.db`

### Changed

- **Code Cleanup**: Removed unused `Any` import from `duplicates.py`

## [3.9.6] - 2026-01-10 *(never released)*

> **Note**: This version was committed but never tagged/released. The queue script
> fix below was incomplete (claimed 3 instances, actually 7). See [Unreleased] for
> the complete fix.

### Added

- **Storage Tier Detection**: Installer now automatically detects NVMe, SSD, and HDD storage
  - Displays detected storage tier for each installation path
  - Warns if database would be placed on slow storage (HDD)
  - Explains performance impact: "SQLite query times: NVMe ~0.002s vs HDD ~0.2s (100x difference)"
  - Option to cancel installation and adjust paths
- **Installed App Documentation**: New documentation at `/opt/audiobooks/`
  - `README.md` - Quick start guide and service overview
  - `CHANGELOG.md` - Version history for installed application
  - `USAGE.md` - Comprehensive usage guide with troubleshooting

### Fixed

- **Proxy hop-by-hop headers**: Fixed `AssertionError: Connection is a "hop-by-hop" header` from Waitress
  - Added `HOP_BY_HOP_HEADERS` filter to `proxy_server.py` (PEP 3333 / RFC 2616 compliance)
  - Prevents silently dropped API responses through reverse proxy
- **Service permissions**: Fixed silent download failures due to directory ownership mismatch
  - Documented in ARCHITECTURE.md with detection script
- **Rebuild queue script** *(incomplete)*: Attempted fix for variable expansion in `build-conversion-queue`
  - Fixed 3 of 7 instances; remaining 4 caused parallelism to fail

### Changed

- **ARCHITECTURE.md**: Added reverse proxy architecture and service permissions sections
- **INSTALL.md**: Added storage tier detection documentation with example output

## [3.9.5] - 2026-01-10

### Added

- **Schema Tracking**: `schema.sql` now tracked in git repository
  - Contains authoritative database schema with all columns, indices, and views
  - Includes `content_type` and `source_asin` columns for periodical classification
  - Added `library_audiobooks` view and `idx_audiobooks_content_type` index
- **Utility Script**: `rnd/update_content_types.py` for syncing content_type from Audible API
  - Fetches content_type for all library items with ASINs
  - Handles Audible's pagination and inconsistent tagging

### Changed

- **Content Filter**: Expanded `AUDIOBOOK_FILTER` to include more content types
  - Now includes: Product, Lecture, Performance, Speech (main library)
  - Excludes: Podcast, Radio/TV Program (Reading Room)
  - Handles NULL content_type for legacy entries

### Fixed

- **Reliability**: Prevent concurrent `build-conversion-queue` processes with flock
  - Multiple simultaneous rebuilds caused race conditions and duplicate conversions
- **Scripts**: Fixed shellcheck warnings in `build-conversion-queue` and `move-staged-audiobooks`
  - SC2188: Use `: >` instead of `>` for file truncation
  - SC2086: Quote numeric variables properly

## [3.9.4] - 2026-01-09

### Added

- **Developer Safeguards**: Pre-commit hook blocks hardcoded paths in scripts and services
  - Rejects commits containing literal paths like `/run/audiobooks`, `/var/lib/audiobooks`, `/srv/audiobooks`
  - Enforces use of configuration variables (`$AUDIOBOOKS_RUN_DIR`, `$AUDIOBOOKS_VAR_DIR`, etc.)
  - Shareable hooks in `scripts/hooks/` with installer script (`scripts/install-hooks.sh`)
- **Database Schema**: Added `content_type` column to audiobooks table
  - Stores Audible content classification (Product, Podcast, Lecture, Performance, Speech, Radio/TV Program)
  - Added `library_audiobooks` view to separate main library from periodicals
  - New index `idx_audiobooks_content_type` for efficient filtering
  - Used by `AUDIOBOOK_FILTER` to exclude periodical content from main library queries

### Changed

- **Runtime Directory**: Changed `AUDIOBOOKS_RUN_DIR` from `/run/audiobooks` to `/var/lib/audiobooks/.run`
  - Fixes namespace isolation issues with systemd's `ProtectSystem=strict` security hardening
  - Using `/run/` directories doesn't work reliably with sandboxed services

### Fixed

- **Security**: Replace insecure `mktemp()` with `mkstemp()` in `google_play_processor.py`
  - Eliminates TOCTOU (time-of-check-time-of-use) race condition vulnerability
- **Reliability**: Add signal trap to converter script for clean FFmpeg shutdown
  - Prevents orphan FFmpeg processes on service stop/restart
- **Code Quality**: Fix missing `import os` in `librivox_downloader.py`
- **Code Quality**: Remove unused `LOG_DIR` variable from `librivox_downloader.py`
- **Code Quality**: Remove unused `PROJECT_DIR` import from `scan_supplements.py`
- **Code Quality**: Add logging for silent exceptions in `duplicates.py` index updates
- **Systemd Services**: Removed `RuntimeDirectory=audiobooks` from all services
  - API, converter, downloader, mover, and periodicals-sync services updated
  - tmpfiles.d now creates `/var/lib/audiobooks/.run` at boot
- **Periodicals Sync**: Fixed SSE FIFO path to use `$AUDIOBOOKS_RUN_DIR` variable
- **Scripts**: Fixed `set -e` failure in log function (changed `$VERBOSE && echo` to `if $VERBOSE; then echo`)

## [3.9.3] - 2026-01-08

### Changed

- **Periodicals (Reading Room)**: Simplified to flat data schema with skip list support
  - Each periodical is now a standalone item (matching Audible's content_type classification)
  - API endpoints use single `asin` instead of parent/child model
  - UI rewritten with details card view for better browsing
  - Added skip list support via `/etc/audiobooks/periodicals-skip.txt`
  - Content types: Podcast, Newspaper/Magazine, Show, Radio/TV Program

### Fixed

- **Mover Service**: Prevented `build-conversion-queue` process stampede
  - Added `flock -n` wrapper to prevent multiple concurrent rebuilds
  - Previously, 167+ zombie processes could accumulate consuming 200% CPU

## [3.9.2] - 2026-01-08

### Fixed

- **Reading Room API**: Fixed 500 Internal Server Error - all `get_db()` calls were missing required `db_path` argument
- **Periodicals Sync Service**: Fixed startup failure - removed non-existent `/var/log/audiobooks` from ReadWritePaths (service logs to systemd journal)

## [3.9.1] - 2026-01-08

### Fixed

- **Systemd Target**: All services now properly bind to `audiobook.target` for correct stop/start behavior during upgrades
  - Added `audiobook.target` to WantedBy for: api, proxy, redirect, periodicals-sync services and timer
  - Added explicit `Wants=` in audiobook.target for all core services and timers
  - Previously only converter/mover responded to `systemctl stop/start audiobook.target`

## [3.9.0] - 2026-01-08

### Added

- **Periodicals "Reading Room"**: New subsystem for episodic Audible content
  - Dedicated page for browsing podcasts, newspapers, meditation series
  - Category filtering (All, Podcasts, News, Meditation, Other)
  - Episode selection with bulk download capability
  - Real-time sync status via Server-Sent Events (SSE)
  - **On-demand refresh button** to sync periodicals index from Audible
  - Twice-daily automatic sync via systemd timer (06:00, 18:00)
  - Skip list integration - periodicals excluded from main library by default
- **Periodicals API Endpoints**:
  - `GET /api/v1/periodicals` - List all periodical parents with counts
  - `GET /api/v1/periodicals/<asin>` - List episodes for a parent
  - `GET /api/v1/periodicals/<asin>/<ep>` - Episode details
  - `POST /api/v1/periodicals/download` - Queue episodes for download
  - `DELETE /api/v1/periodicals/download/<asin>` - Cancel queued download
  - `GET /api/v1/periodicals/sync/status` - SSE stream for sync status
  - `POST /api/v1/periodicals/sync/trigger` - Manually trigger sync
  - `GET /api/v1/periodicals/categories` - List categories with counts
- **New Database Tables**: `periodicals` (content index), `periodicals_sync_status` (sync tracking)
- **New Systemd Units**: `audiobook-periodicals-sync.service`, `audiobook-periodicals-sync.timer`
- **Security**: XSS-safe DOM rendering using textContent and createElement (no innerHTML)
- **Technology**: HTMX for declarative interactions, SSE for real-time updates

### Changed

- **Library Header**: Added "Reading Room" navigation link next to "Back Office"
- **CSS Layout**: Header navigation now uses flex container for multiple links

### Fixed

- **Security**: Pinned minimum versions for transitive dependencies with CVEs
  - urllib3>=2.6.3 (CVE-2026-21441)
  - h11>=0.16.0 (CVE-2025-43859)
- **Security**: Fixed exception info exposure in position_sync.py (now returns generic error messages)
- **Code Cleanup**: Removed dead CSS code (banker-lamp classes) from utilities.css

## [3.8.0] - 2026-01-07

### Added

- **Position Sync with Audible**: Bidirectional playback position synchronization with Audible cloud
  - "Furthest ahead wins" conflict resolution - you never lose progress
  - Seamlessly switch between Audible apps and self-hosted library
  - Sync single books or batch sync all audiobooks with ASINs
  - Position history tracking for debugging and progress review
- **Position Sync API Endpoints**:
  - `GET /api/position/<id>` - Get position for a single audiobook
  - `PUT /api/position/<id>` - Update local playback position (from web player)
  - `POST /api/position/sync/<id>` - Sync single book with Audible
  - `POST /api/position/sync-all` - Batch sync all books with ASINs
  - `GET /api/position/syncable` - List all syncable audiobooks
  - `GET /api/position/history/<id>` - Get position history for a book
  - `GET /api/position/status` - Check if position sync is available
- **Web Player Integration**: Dual-layer position storage (localStorage + API)
  - Automatic position save every 15 seconds during playback
  - Resume from best position (furthest ahead from cache or API)
  - Immediate flush on player close
- **Credential Management**: Encrypted Audible auth password storage using Fernet (PBKDF2)
- **ASIN Population Tool**: `rnd/populate_asins.py` matches local books to Audible library
- **Documentation**: New comprehensive `docs/POSITION_SYNC.md` guide with:
  - Setup prerequisites and configuration steps
  - First sync instructions with batch-sync command
  - Ongoing sync maintenance patterns
  - API reference with examples
  - Troubleshooting guide

### Changed

- **Architecture Docs**: Added Position Sync Architecture section with data flow diagrams
- **README**: Added Position Sync section with quick setup guide

## [3.7.2] - 2026-01-07

### Added

- **Position Sync with Audible**: Bidirectional playback position synchronization with Audible cloud
  - "Furthest ahead wins" conflict resolution - you never lose progress
  - Seamlessly switch between Audible apps and self-hosted library
  - Sync single books or batch sync all audiobooks with ASINs
  - Position history tracking for debugging and progress review
- **Position Sync API Endpoints**:
  - `GET /api/position/<id>` - Get position for a single audiobook
  - `PUT /api/position/<id>` - Update local playback position (from web player)
  - `POST /api/position/sync/<id>` - Sync single book with Audible
  - `POST /api/position/sync-all` - Batch sync all books with ASINs
  - `GET /api/position/syncable` - List all syncable audiobooks
  - `GET /api/position/history/<id>` - Get position history for a book
  - `GET /api/position/status` - Check if position sync is available
- **Web Player Integration**: Dual-layer position storage (localStorage + API)
  - Automatic position save every 15 seconds during playback
  - Resume from best position (furthest ahead from cache or API)
  - Immediate flush on player close
- **Credential Management**: Encrypted Audible auth password storage using Fernet (PBKDF2)
- **ASIN Population Tool**: `rnd/populate_asins.py` matches local books to Audible library
- **Documentation**: New comprehensive `docs/POSITION_SYNC.md` guide with:
  - Setup prerequisites and configuration steps
  - First sync instructions with batch-sync command
  - Ongoing sync maintenance patterns
  - API reference with examples
  - Troubleshooting guide

### Changed

- **Architecture Docs**: Added Position Sync Architecture section with data flow diagrams
- **README**: Added Position Sync section with quick setup guide
- **Service Management**: Renamed `audiobooks-scanner.timer` to `audiobook-downloader.timer` in API
  and helper script to match actual systemd unit name

### Fixed

- **Download Feature**: Fixed "Read-only file system" error when downloading audiobooks
  - Added `/run/audiobooks` to `ReadWritePaths` in API service for lock files and temp storage
- **Vacuum Database**: Fixed "disk I/O error" when vacuuming database
  - Added `PRAGMA temp_store = MEMORY` to avoid temp file creation in sandboxed environment
- **Service Timer Control**: Fixed "Unit not found" error when starting/stopping timer
  - Updated service name from `audiobooks-scanner.timer` to `audiobook-downloader.timer`

## [3.7.1] - 2026-01-05

### Added

- **Duplicate Deletion**: Added delete capability for checksum-based duplicates in Back Office
  - New API endpoint `POST /api/duplicates/delete-by-path` for path-based deletion
  - Library checksum duplicates now show checkboxes for selection
  - Source checksum duplicates also support deletion (file-only, not in database)
  - Removed "manual deletion required" notice - duplicates can now be deleted from the UI

### Changed

- **Service Management**: Renamed `audiobooks-scanner.timer` to `audiobook-downloader.timer` in API
  and helper script to match actual systemd unit name
- **API Service**: Updated systemd service `ReadWritePaths` to include Library and Sources directories
  - Required for API to delete duplicate files (previously had read-only access)

### Fixed

- **Download Feature**: Fixed "Read-only file system" error when downloading audiobooks
  - Added runtime directory to `ReadWritePaths` in API service for lock files and temp storage
- **Vacuum Database**: Fixed "disk I/O error" when vacuuming database
  - Added `PRAGMA temp_store = MEMORY` to avoid temp file creation in sandboxed environment
- **Service Timer Control**: Fixed "Unit not found" error when starting/stopping timer
  - Updated service name from `audiobooks-scanner.timer` to `audiobook-downloader.timer`

## [3.7.0.1] - 2026-01-04

### Changed

- **Documentation**: Mark v3.5.x as end-of-life (no security patches or updates)

## [3.7.0] - 2026-01-04

### Changed

- **UI Styling**: Changed dark green text on dark backgrounds to cream-light for better contrast
  - Progress output text, success stats, active file indicators now use `--cream-light`

### Fixed

- **upgrade.sh**: Fixed non-interactive upgrade failures in systemd service
  - Fixed arithmetic increment `((issues_found++))` causing exit code 1 with `set -e`
  - Changed to `issues_found=$((issues_found + 1))` which always succeeds
- **upgrade-helper-process**: Auto-confirm upgrade prompts
  - Pipe "y" to upgrade script since user already confirmed via web UI
  - Fixes `read` command failing with no TTY in systemd context

## [3.6.4.1] - 2026-01-04

### Added

- **CSS Customization Guide**: New `docs/CSS-CUSTOMIZATION.md` documenting how to customize
  colors, fonts, shadows, and create custom themes for the web UI

### Changed

- **UI Styling**: Enhanced visual depth and contrast across web interface
  - Darkened header sunburst background for better separation from content
  - Brightened all cream-colored text (85% opacity → 100% with cream-light color)
  - Added shadow elevation system to theme for consistent depth cues
  - Matched Back Office header/background styling to main Library page
- **Back Office**: Removed hardcoded version from header (available in System tab)

### Fixed

- **Upgrade Button**: Fixed confirm dialog always resolving as "Cancel"
  - `confirmAction()` was resolving with `false` before `resolve(true)` could run
  - Clicking "Confirm" on upgrade dialog now properly triggers the upgrade
- **Duplicate Detection**: Improved detection of already-converted audiobooks
  - Added word-set matching for titles with same words in different order
    (e.g., "Bill Bryson's... Ep. 1: Title" vs "Ep. 1: Title (Bill Bryson's...)")
  - Added title fallback matching for ASIN files (catches same-book-different-ASIN scenarios)
  - Added 2-word prefix matching for title variations
    (e.g., "Blue Belle Burke Book 3" matches "Blue Belle: A Burke Novel 3")

## [3.6.4] - 2026-01-04

### Fixed

- **upgrade.sh**: Self-healing tarball extraction with flexible pattern matching
  - Now tries multiple directory patterns (`audiobook-manager-*`, `audiobooks-*`, `Audiobook-Manager-*`)
  - Fallback pattern for any versioned directory (`*-[0-9]*`)
  - Added debug output showing temp dir contents on extraction failure
  - Prevents bootstrap problems where old upgrade scripts can't upgrade themselves

## [3.6.3] - 2026-01-03

### Fixed

- **upgrade.sh**: Fixed GitHub release extraction failing with "Could not find extracted directory"
  - Changed glob pattern from `audiobooks-*` to `audiobook-manager-*` to match actual tarball structure
- **upgrade.sh**: Fixed project upgrade (`--from-project`) failing with exit code 1 when no upgrade needed
  - Now exits cleanly with code 0 when versions are identical (matches GitHub mode behavior)
  - Fixes web UI upgrade from project showing "Upgrade failed" when already up to date

## [3.6.2] - 2026-01-03

### Changed

- **utilities_system.py**: Project discovery now searches multiple paths instead of a hardcoded
  maintainer directory — checks `AUDIOBOOKS_PROJECT_DIR` env, `~/ClaudeCodeProjects`,
  `~/projects`, and `/opt/projects`

### Fixed

- Version sync: Updated `install-manifest.json`, `Dockerfile`, `CLAUDE.md`, and
  `docs/ARCHITECTURE.md` to match VERSION file (3.6.1 → now 3.6.2)
- Removed unused imports in `scan_audiobooks.py` (re-exported from `metadata_utils` for
  backwards compatibility with tests)
- Added `.claudeignore` to exclude `.snapshots/` from Claude Code settings scanning

## [3.6.1] - 2026-01-03

### Added

- **Privilege-separated helper service**: System operations (service control, upgrades) now work
  with the API's `NoNewPrivileges=yes` security hardening via a helper service pattern
  - `audiobook-upgrade-helper.service`: Runs privileged operations as root
  - `audiobook-upgrade-helper.path`: Watches for request files to trigger helper
  - Control files stored in `/var/lib/audiobooks/.control/` (avoids systemd namespace issues)

### Changed

- **API utilities_system.py**: Refactored from direct sudo calls to file-based IPC with helper
- **install.sh/upgrade.sh**: Now deploy the helper service units

### Fixed

- Service control (start/stop/restart) from web UI now works with sandboxed API
- Upgrade from web UI now works with `NoNewPrivileges=yes` security hardening
- Race condition in status polling that caused false failure responses

## [3.6.0] - 2026-01-03

### Added

- **Audible Sync tab**: New Back Office section for syncing metadata from Audible library exports
  - Sync Genres: Match audiobooks to Audible entries and populate genre fields
  - Update Narrators: Fill in missing narrator information from Audible data
  - Populate Sort Fields: Generate author_sort and title_sort for proper alphabetization
  - Prerequisites check: Verifies library_metadata.json exists before operations
- **Pipeline Operations**: Download Audiobooks, Rebuild Queue, Cleanup Indexes accessible from UI
- **Tooltips**: Comprehensive tooltips on all buttons and action items for discoverability
- **CSS modular architecture**: Separated styles into focused modules:
  - `theme-art-deco.css`: Art Deco color palette, typography, decorative elements
  - `layout.css`: Grid systems, card layouts, responsive breakpoints
  - `components.css`: Buttons, badges, status indicators, forms
  - `sidebar.css`: Collections panel with pigeon-hole design
  - `player.css`: Audio player styling
  - `modals.css`: Dialog and modal styling
- **Check Audible Prerequisites endpoint**: `/api/utilities/check-audible-prereqs`

### Changed

- **Art Deco theme applied globally**: Complete visual redesign across entire application:
  - Dark geometric diamond background pattern
  - Gold, cream, and charcoal color palette
  - Sunburst headers with chevron borders
  - Stepped corners on book cards
  - High-contrast dark inputs and dropdowns
  - Enhanced banker's lamp SVG with glow effect
  - Filing cabinet tab navigation with pigeon-hole metaphor
- Updated Python script API endpoints to use `--execute` flag (dry-run is default)
- Improved column balance with `align-items: stretch` for equal card heights
- Database tab reorganized into balanced 2x2 card layout

### Fixed

- Removed duplicate API endpoint definitions causing Flask startup failures
- Fixed bash `log()` functions to work with `set -e` (use if/then instead of &&)
- Fixed genre sync, narrator sync, and sort field population API argument handling
- Fixed cream-on-cream contrast issues in Back Office intro cards
- Fixed light background on form inputs and dropdowns throughout application

## [3.5.0] - 2026-01-03

> ⚠️ **END OF LIFE - NO LONGER SUPPORTED**
>
> The 3.5.x branch reached end-of-life with the release of v3.7.0.
>
> - **No further updates** will be released for 3.5.x
> - **No security patches** - upgrade to 3.7.0+ immediately
> - **Migration required**: v3.5.0 was the last version supporting the legacy monolithic API (`api.py`)
>
> Users still on 3.5.x must upgrade to v3.7.0 or later. See [upgrade documentation](docs/ARCHITECTURE.md).

### Added

- **Checksum tracking**: MD5 checksums (first 1MB) generated automatically during download and move operations
- **Generate Checksums button**: New Utilities maintenance feature for Sources AND Library with hover tooltips
- **Index cleanup script**: `cleanup-stale-indexes` removes entries for deleted files from all indexes
- Automatic index cleanup: Deleted files are removed from checksum indexes via delete operations
- Real-time index updates after each conversion completes
- Prominent remaining summary box in Conversion Monitor
- Inline database import in Back Office UI

### Changed

- **Bulk Operations redesign**: Clear step-by-step workflow with explanatory intro, descriptive filter options, and use-case examples
- **Conversion queue**: Hybrid ASIN + title matching for accurate queue building
- Removed redundant "Audiobooks" tab from Back Office (audiobook search available on main library page)
- Updated "Generate Hashes" button tooltip to clarify it regenerates ALL hashes
- Download and mover services now append checksums to index files in real-time
- Mover timing optimization: reduced file age check from 5min to 1min, polling from 5min to 30sec

### Fixed

- Fixed chapters.json ASIN extraction in cleanup script (ASINs are in JSON content, not filename)
- Queue builder robustness: title normalization, subshell issues, edition handling
- Version display fixes in Back Office header

## [3.4.2] - 2026-01-02

### Changed

- Refactored utilities.py (1067 lines) into 4 focused sub-modules:
  - `utilities_crud.py`: CRUD operations (259 lines)
  - `utilities_db.py`: Database maintenance (291 lines)
  - `utilities_ops.py`: Async operations with progress tracking (322 lines)
  - `utilities_conversion.py`: Conversion monitoring with extracted helpers (294 lines)
- Refactored scanner modules with new shared `metadata_utils.py`:
  - Extracted genre taxonomy, topic keywords, and metadata extraction helpers
  - `scan_audiobooks.py`: D(24) → A(3) complexity on main function
  - `add_new_audiobooks.py`: D(21) → C(13) max complexity
  - Average scanner complexity now B(5.2)
- Reduced average cyclomatic complexity from D (high) to A (3.7)
- Extracted helper functions (`get_ffmpeg_processes`, `parse_job_io`, `get_system_stats`) for testability

### Fixed

- Fixed conversion progress showing "100% Complete" while active FFmpeg processes still running
- Fixed REMAINING and QUEUE SIZE showing 0 when conversions are in-progress (now shows active count)
- Removed unused imports and variables (code cleanup)
- Removed orphaned test fixtures from conftest.py
- Updated Dockerfile version default to match current VERSION

## [3.4.1] - 2026-01-02

### Added

- Comprehensive ARCHITECTURE.md guide with:
  - System component diagrams and symlink architecture
  - Install, upgrade, and migrate workflow diagrams
  - Storage tier recommendations by component type
  - Filesystem recommendations (ext4, XFS, Btrfs, ZFS, F2FS)
  - Kernel compatibility matrix (LTS through rolling release)
  - I/O scheduler recommendations
- Installed directory structure documentation in README.md

### Changed

- `install.sh` now uses `/opt/audiobooks` as canonical install location instead of `/usr/local/lib/audiobooks`
- Wrapper scripts now source from `/opt/audiobooks/lib/audiobook-config.sh` (canonical path)
- Added backward-compatibility symlink `/usr/local/lib/audiobooks` → `/opt/audiobooks/lib/`
- `install.sh` now automatically enables and starts services after installation (no manual step needed)
- `migrate-api.sh` now stops services before migration and starts them after (proper lifecycle management)
- `/etc/profile.d/audiobooks.sh` now sources from canonical `/opt/audiobooks/lib/` path

### Fixed

- Fixed `install.sh` to create symlinks in `/usr/local/bin/` instead of copying scripts
- Fixed proxy server to forward `/covers/` requests to API backend

## [3.4.0] - 2026-01-02

### Added

- Per-job conversion stats with progress percentage and throughput (MiB/s)
- Sortable Active Conversions list (by percent, throughput, or name)
- Expandable conversion details panel in Back Office UI
- Text-search based collection subgenres: Short Stories & Anthologies, Action & Adventure, Historical Fiction
- Short Stories collection detects: editor in author field, ": Stories" suffix, "Complete/Collected" patterns

### Changed

- Active conversions now use light background with dark text for better readability
- Cover art now stored in data directory (`${AUDIOBOOKS_DATA}/.covers`) instead of application directory
- Config template uses `${AUDIOBOOKS_DATA}` references for portability across installations
- Scripts now installed to `/opt/audiobooks/scripts/` (canonical) with symlinks in `/usr/local/bin/`
- Clear separation: `/opt/audiobooks/` (application), `${AUDIOBOOKS_DATA}/` (user data), `/var/lib/` (database)

### Fixed

- **CRITICAL**: Fixed `DATA_DIR` config not reading from `/etc/audiobooks/audiobooks.conf`, which caused "Reimport Database" to read from test fixtures instead of production data
- Fixed collection genre queries to match actual database genre names (Fiction, Sci-Fi & Fantasy, etc.)
- Fixed queue count sync - now shows actual remaining files instead of stale queue.txt count
- Fixed cover serving to use `COVER_DIR` from config instead of hardcoded path
- Fixed proxy server to forward `/covers/` requests to API backend (was returning 404)
- Fixed `install.sh` to create symlinks in `/usr/local/bin/` instead of copying scripts (upgrades now automatically update commands)
- Removed false-positive Romance collection (was matching "Romantics" literary movement and "Neuromancer")
- Added test data validation in `import_to_db.py` to prevent importing test fixtures
- Fixed Docker entrypoint paths: `api.py` → `api_server.py`, `web-v2` → `web`
- Fixed UI contrast and added ionice for faster conversions
- Improved conversion details panel legibility and data display
- Cleaned up obsolete scripts and symlinks from user data directory

## [3.3.1] - 2026-01-01

### Changed

- Upgrade script now automatically stops services before upgrade and restarts them after
- Removed manual "Remember to restart services" reminder (now handled automatically)
- Service status summary displayed after upgrade completes

## [3.3.0] - 2026-01-01

### Added

- Conversion Monitor in Back Office web UI with real-time progress bar, rate calculation, and ETA
- `/api/conversion/status` endpoint returning file counts, active ffmpeg processes, and system stats
- ProgressTracker class in scanner with visual progress bar (█░), rate, and ETA display
- `build-conversion-queue` script for index-based queue building with ASIN + unique non-ASIN support
- `find-duplicate-sources` script for identifying duplicate .aaxc files
- Incremental audiobook scanner with progress tracking UI
- Ananicy rules for ffmpeg priority tuning during conversions

### Changed

- Scanner now shows visual progress bar instead of simple percentage output
- Conversion queue includes unique non-ASIN files that have no ASIN equivalent

### Fixed

- Type safety improvements across codebase
- Version sync between project files
- Duplicate file handling in source directory

## [3.2.1] - 2025-12-30

### Added

- Docker build job to release workflow for automated container builds

### Changed

- Increased default parallel conversion jobs from 8 to 12
- Removed redundant config fallbacks from scripts (single source of truth in audiobook-config.sh)

### Fixed

- Updated documentation to v3.2.0 and fixed obsolete paths

## [3.2.0] - 2025-12-29

### Added

- Standalone installation via GitHub releases (`bootstrap-install.sh`)
- GitHub-based upgrade system (`audiobook-upgrade --from-github`)
- Release automation workflow (`.github/workflows/release.yml`)
- Release tarball builder (`create-release.sh`)

### Changed

- Renamed repository from `audiobook-toolkit` to `Audiobook-Manager`
- Removed Flask-CORS dependency (CORS now handled natively)
- Updated all documentation to reflect new repository name

### Removed

- Deleted monolithic `api.py` (2,244 lines) - superseded by `api_modular/`
- Deleted legacy `web.legacy/` directory - superseded by `web-v2/`

### Fixed

- Flask blueprint double-registration error in `api_modular`
- SQL injection vulnerability in `generate_hashes.py`
- Configuration path mismatch after repository rename

## [3.1.1] - 2025-12-29

### Fixed

- RuntimeDirectoryMode changed from 0755 to 0775 to allow group write access, fixing permission errors when running downloader from desktop shortcuts

## [3.1.0] - 2025-12-29

### Added

- Install manifest (`install-manifest.json`) for production validation
- API architecture selection and migration tools (`migrate-api.sh`)
- Modular Flask Blueprint architecture (`api_modular/`)
- Deployment infrastructure with dev configuration
- Post-install permission verification with umask 022

### Changed

- Refactored codebase with linting fixes and test migration to api_modular

### Fixed

- Resolved 7 hanging tests by correcting mock paths in test suite
- Fixed 13 shellcheck warnings across shell scripts
- Resolved 18 mypy type errors across Python modules
- Addressed security vulnerabilities and code quality issues

## [3.0.5] - 2025-12-27

### Security

- Fixed SQL injection vulnerability in genre query functions
- Docker container now runs as non-root user
- Added input escaping for LIKE patterns

### Changed

- Pinned Docker base image to python:3.11.11-slim
- Standardized port configuration (8443 for HTTPS, 8080 for HTTP redirect)
- Updated Flask version constraint to >=3.0.0

### Added

- LICENSE file (MIT)
- CONTRIBUTING.md with contribution guidelines
- .env.example template for easier setup
- This CHANGELOG.md

## [3.0.0] - 2025-12-25

### Added

- Modular API architecture (api_modular/ blueprints)
- PDF supplements support with viewer
- Multi-source audiobook support (experimental)
- HTTPS support with self-signed certificates
- Docker multi-platform builds (amd64, arm64)

### Changed

- Migrated from monolithic api.py to Flask Blueprints
- Improved test coverage (234 tests)
- Enhanced deployment scripts with dry-run support

### Fixed

- Cover art extraction for various formats
- Database import performance improvements
- CORS configuration for cross-origin requests

## [2.0.0] - 2024-11-28

### Added

- Web-based audiobook browser
- Search and filtering capabilities
- Cover art display and caching
- Audiobook streaming support
- SQLite database backend
- Docker containerization
- Systemd service integration

### Changed

- Complete rewrite from shell scripts to Python/Flask

## [1.0.0] - 2024-09-15

### Added

- Initial release
- AAXtoMP3 converter integration
- Basic audiobook scanning
- JSON metadata export

<!-- 8.5.0 and 8.6.0 were staged locally and never published as GitHub releases; their
     comparison links use the commit SHAs that bounded them (v8.5.0 / v8.6.0 tags do not exist on GitHub). -->
[Unreleased]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.7.1...HEAD
[8.7.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.7.0...v8.7.1
[8.7.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/9de8f3b5...v8.7.0
[8.6.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/d30d83a6...9de8f3b5
[8.5.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.3.7...d30d83a6
[8.4.3.7]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.3.6...v8.4.3.7
[8.4.3.6]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.3.5...v8.4.3.6
[8.4.3.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.3.4...v8.4.3.5
[8.4.3.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.3.3...v8.4.3.4
[8.4.3.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.3.2...v8.4.3.3
[8.4.3.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.3.1...v8.4.3.2
[8.4.3.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.3...v8.4.3.1
[8.4.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.2.5...v8.4.3
[8.4.2.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.2.4...v8.4.2.5
[8.4.2.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.2.3...v8.4.2.4
[8.4.2.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.2.2...v8.4.2.3
[8.4.2.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.2.1...v8.4.2.2
[8.4.2.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.2.0...v8.4.2.1
[8.4.2.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.1.0...v8.4.2.0
[8.4.1.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.0.3...v8.4.1.0
[8.4.0.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.0.2...v8.4.0.3
[8.4.0.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.0.1...v8.4.0.2
[8.4.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.4.0.0...v8.4.0.1
[8.4.0.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.10.7...v8.4.0.0
[8.3.10.7]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.10.6...v8.3.10.7
[8.3.10.6]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.10.5...v8.3.10.6
[8.3.10.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.10.4...v8.3.10.5
[8.3.10.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.10.3...v8.3.10.4
[8.3.10.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.10.2...v8.3.10.3
[8.3.10.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.10.1...v8.3.10.2
[8.3.10.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.10...v8.3.10.1
[8.3.10]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.9...v8.3.10
[8.3.9]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.14...v8.3.9
[8.3.8.14]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.13...v8.3.8.14
[8.3.8.13]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.12...v8.3.8.13
[8.3.8.12]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.11...v8.3.8.12
[8.3.8.11]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.10...v8.3.8.11
[8.3.8.10]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.9...v8.3.8.10
[8.3.8.9]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.8...v8.3.8.9
[8.3.8.8]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.7...v8.3.8.8
[8.3.8.7]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.6...v8.3.8.7
[8.3.8.6]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.5...v8.3.8.6
[8.3.8.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.4...v8.3.8.5
[8.3.8.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.3...v8.3.8.4
[8.3.8.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.2...v8.3.8.3
[8.3.8.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8.1...v8.3.8.2
[8.3.8.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.8...v8.3.8.1
[8.3.8]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.7.1...v8.3.8
[8.3.7.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.7...v8.3.7.1
[8.3.7]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.6...v8.3.7
[8.3.6]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.2...v8.3.6
[8.3.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.1...v8.3.2
[8.3.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.0.1...v8.3.1
[8.3.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.3.0...v8.3.0.1
[8.3.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.3.6...v8.3.0
[8.2.3.6]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.3.5...v8.2.3.6
[8.2.3.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.3.4...v8.2.3.5
[8.2.3.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.3.3...v8.2.3.4
[8.2.3.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.3.2...v8.2.3.3
[8.2.3.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.3...v8.2.3.2
[8.2.3.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.3...v8.2.3.1
[8.2.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.2.1...v8.2.3
[8.2.2.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.2...v8.2.2.1
[8.2.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.1.1...v8.2.2
[8.2.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.1...v8.2.1.1
[8.2.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.0.2...v8.2.1
[8.2.0.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.0.1...v8.2.0.2
[8.2.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.2.0...v8.2.0.1
[8.2.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.1.2...v8.2.0
[8.1.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.1.1...v8.1.2
[8.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.1.0...v8.1.1
[8.1.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.4.1...v8.1.0
[8.0.4.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.4...v8.0.4.1
[8.0.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.3.2...v8.0.4
[8.0.3.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.3.1...v8.0.3.2
[8.0.3.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.3...v8.0.3.1
[8.0.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.2.2...v8.0.3
[8.0.2.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.2.1...v8.0.2.2
[8.0.2.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.2...v8.0.2.1
[8.0.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.1.5...v8.0.2
[8.0.1.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.1.4...v8.0.1.5
[8.0.1.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.1.3...v8.0.1.4
[8.0.1.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.1.2...v8.0.1.3
[8.0.1.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.1.1...v8.0.1.2
[8.0.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.1...v8.0.1.1
[8.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v8.0.0...v8.0.1
[8.0.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.6.1...v8.0.0
[7.6.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.6.0...v7.6.1
[7.6.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.5.3...v7.6.0
[7.5.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.5.2.1...v7.5.3
[7.5.2.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.5.2...v7.5.2.1
[7.5.1.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.5.1.2...v7.5.1.3
[7.5.1.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.5.1.1...v7.5.1.2
[7.5.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.5.1...v7.5.1.1
[7.5.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.5.0...v7.5.1
[7.5.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.4.2...v7.5.0
[7.4.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.4.1.2...v7.4.2
[7.4.1.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.4.1.1...v7.4.1.2
[7.4.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.4.1...v7.4.1.1
[7.4.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.3.0.1...v7.4.1
[7.3.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.3.0...v7.3.0.1
[7.3.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.2.1.1...v7.3.0
[7.2.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.2.1...v7.2.1.1
[7.2.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.2.0...v7.2.1
[7.2.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.1.3.4...v7.2.0
[7.1.3.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.1.3.3...v7.1.3.4
[7.1.3.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.1.3.2...v7.1.3.3
[7.1.3.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.1.3.1...v7.1.3.2
[7.1.3.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.1.3...v7.1.3.1
[7.1.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.1.2.1...v7.1.3
[7.1.2.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.1.2...v7.1.2.1
[7.1.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.1.1.1...v7.1.2
[7.1.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.1.1...v7.1.1.1
[7.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.1.0...v7.1.1
[7.1.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.0.2...v7.1.0
[7.0.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.0.1...v7.0.2
[7.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v7.0.0...v7.0.1
[7.0.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.2.4...v7.0.0
[6.7.2.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.2.3...v6.7.2.4
[6.7.2.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.2.2...v6.7.2.3
[6.7.2.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.2.1...v6.7.2.2
[6.7.2.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.2...v6.7.2.1
[6.7.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.1.5...v6.7.2
[6.7.1.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.1.4...v6.7.1.5
[6.7.1.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.1.3...v6.7.1.4
[6.7.1.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.1.2...v6.7.1.3
[6.7.1.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.1.1...v6.7.1.2
[6.7.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.1...v6.7.1.1
[6.7.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.0.3...v6.7.1
[6.7.0.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.0.2...v6.7.0.3
[6.7.0.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.0.1...v6.7.0.2
[6.7.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.7.0...v6.7.0.1
[6.7.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.7...v6.7.0
[6.6.7]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.6.1...v6.6.7
[6.6.6.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.6...v6.6.6.1
[6.6.6]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.5.1...v6.6.6
[6.6.5.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.5...v6.6.5.1
[6.6.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.4...v6.6.5
[6.6.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.3...v6.6.4
[6.6.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.2.6...v6.6.3
[6.6.2.6]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.2.5...v6.6.2.6
[6.6.2.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.2.4...v6.6.2.5
[6.6.2.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.2.3...v6.6.2.4
[6.6.2.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.2.2...v6.6.2.3
[6.6.2.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.2.1...v6.6.2.2
[6.6.2.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.2...v6.6.2.1
[6.6.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.1.1...v6.6.2
[6.6.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.1...v6.6.1.1
[6.6.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.6.0...v6.6.1
[6.6.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.5.0.1...v6.6.0
[6.5.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.5.0...v6.5.0.1
[6.5.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.4.0.1...v6.5.0
[6.4.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.4.0...v6.4.0.1
[6.4.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.3.0...v6.4.0
[6.3.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.2.0.1...v6.3.0
[6.2.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.2.0...v6.2.0.1
[6.2.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.1.3...v6.2.0
[6.1.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.1.2.1...v6.1.3
[6.1.2.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.1.2...v6.1.2.1
[6.1.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.1.1...v6.1.2
[6.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.1.0...v6.1.1
[6.1.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v6.0.0...v6.1.0
[6.0.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v5.0.2...v6.0.0
[5.0.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v5.0.1.1...v5.0.2
[5.0.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v5.0.1...v5.0.1.1
[5.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v5.0.0...v5.0.1
[5.0.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v4.1.2...v5.0.0
[4.1.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v4.1.1...v4.1.2
[4.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v4.1.0...v4.1.1
[4.1.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v4.0.5...v4.1.0
[4.0.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v4.0.4...v4.0.5
[4.0.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v4.0.3...v4.0.4
[4.0.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v4.0.2...v4.0.3
[4.0.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v4.0.1...v4.0.2
[4.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v4.0.0.2...v4.0.1
[4.0.0.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v4.0.0.1...v4.0.0.2
[4.0.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v4.0.0...v4.0.0.1
[4.0.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.11.2...v4.0.0
[3.11.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.11.1...v3.11.2
[3.11.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.11.0...v3.11.1
[3.11.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.10.1...v3.11.0
[3.10.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.10.0...v3.10.1
[3.10.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.9.8...v3.10.0
[3.9.8]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.9.7...v3.9.8
[3.9.7]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.9.6...v3.9.7
[3.9.6]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.9.5...v3.9.6
[3.9.5.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.9.5...v3.9.5.1
[3.9.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.9.4...v3.9.5
[3.9.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.9.3...v3.9.4
[3.9.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.9.2...v3.9.3
[3.9.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.9.1...v3.9.2
[3.9.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.9.0...v3.9.1
[3.9.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.8.0...v3.9.0
[3.8.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.7.2...v3.8.0
[3.7.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.7.1...v3.7.2
[3.7.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.7.0.1...v3.7.1
[3.7.0.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.7.0...v3.7.0.1
[3.7.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.6.4.1...v3.7.0
[3.6.4.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.6.4...v3.6.4.1
[3.6.4]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.6.3...v3.6.4
[3.6.3]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.6.2...v3.6.3
[3.6.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.6.1...v3.6.2
[3.6.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.6.0...v3.6.1
[3.6.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.5.0...v3.6.0
[3.5.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.4.2...v3.5.0
[3.4.2]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.4.1...v3.4.2
[3.4.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.4.0...v3.4.1
[3.4.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.3.1...v3.4.0
[3.3.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.3.0...v3.3.1
[3.3.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.2.1...v3.3.0
[3.2.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.2.0...v3.2.1
[3.2.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.1.1...v3.2.0
[3.1.1]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.1.0...v3.1.1
[3.1.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.0.5...v3.1.0
[3.0.5]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v3.0.0...v3.0.5
[3.0.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v2.0.0...v3.0.0
[2.0.0]: https://github.com/TheBoscoClub/Audiobook-Manager/compare/v1.0.0...v2.0.0
[1.0.0]: https://github.com/TheBoscoClub/Audiobook-Manager/releases/tag/v1.0.0
