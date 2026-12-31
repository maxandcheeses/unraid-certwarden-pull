# AGENTS.md

Guidance for AI coding agents working in this repo: **Cert Warden Pull** (`certwarden-pull`), an Unraid plugin
that pulls the server's TLS certificate from [Cert Warden](https://www.certwarden.com/) and installs it as the
webGUI certificate. See `README.md` for what the plugin does for users.

## Layout

```
certwarden-pull.plg        plugin manifest: version, pkgURL, pkgMD5, CHANGES, install/remove scripts
build.sh                   packages source/certwarden-pull/ into certwarden-pull-<version>-noarch.txz
source/certwarden-pull/    files installed onto Unraid, mirroring their target paths
  usr/local/emhttp/plugins/certwarden-pull/
    CertWardenPull.page    Settings -> User Utilities page (Menu="Utilities"); URL is /Settings/CertWardenPull
    include/exec.php       JSON backend for the page
    scripts/certwarden-pull  the puller (bash); linked to /usr/local/sbin/certwarden-pull by the .plg
    README.md              description shown on Unraid's Plugins page
.claude/agents/release-manager.md   release workflow (version bump, build, tag, GitHub release)
tests/smoke/                smoke test against a mock Cert Warden (Docker), see below
```

Runtime files on the server (not in the repo):

| Path | What |
|---|---|
| `/boot/config/plugins/certwarden-pull/certwarden-pull.cfg` | settings, including API keys (mode 600) |
| `/boot/config/plugins/certwarden-pull/certwarden-pull.cron` | written by `certwarden-pull apply-schedule`, merged by `update_cron` |
| `/var/log/certwarden-pull.log` | the plugin's log (RAM, last 1000 lines); also sent to syslog with the tag `certwarden-pull` |
| `/var/run/certwarden-pull.lock` | `flock` lock so two runs never overlap |

## Rules

### Nothing site-specific is hardcoded
Every value a user might change is a setting, editable on the page and with `certwarden-pull setup`. Host, IP,
names and keys have **no** default. Only generic defaults are allowed (port 4055, `/certwarden`, the standard
Unraid bundle path, and so on). Never commit a real host name, IP, certificate name or key, in code, examples or
CHANGES.

### Adding a setting means touching all of these
1. `KEYS` and the defaults block in `scripts/certwarden-pull`.
2. `DEFAULTS` in `include/exec.php`, plus validation in the `save` action.
3. A form field in `CertWardenPull.page`. `render()` fills fields by `name=` automatically.
4. `cmd_setup` in the script, if it should be asked on the command line.
5. The settings table in `README.md`.

### Config file format
`KEY="value"`, one per line. Both the script (`read_conf`) and PHP (`read_conf`) **parse** it with the same
regex, accepting only known keys. Never `source`/`.` it, and never `eval` it. Values must not contain `"` or
newlines (both writers reject them). Don't switch PHP to `parse_ini_file`: it mangles values such as yes, no,
true and none.

### Secrets
- `CW_CERT_APIKEY` and `CW_KEY_APIKEY` are never in the `status` response. Status only sends `*_SET` booleans.
- The page shows saved keys only through `action=reveal`, which is POST only.
- On save, a blank key field means "keep the saved key".
- Don't print the keys in logs, command output, or while debugging on the server (`grep -v APIKEY` the cfg).

### webGUI / PHP
- Any request that changes something must be a POST carrying `csrf_token` (`$var['csrf_token']`, injected into
  the page). Unraid's `local_prepend.php` rejects POSTs without it, before `exec.php` even runs.
- Keep all CSS scoped under `#certwarden-pull`, and JS inside the page's IIFE. The page shares the DOM with the
  rest of the webGUI.
- The page has `Markdown="false"`. Keep it.
- Icon: `certwarden-pull.png` (made from `icon.svg`; black and white here, unlike the siblings' blue one, on a black
  tile so it shows on light and dark themes), shipped twice because Unraid looks in two folders:
  `images/` for the page's `Icon` (Settings tile) and the `.plg`'s `icon` (Plugins page), `icons/` for the page's
  `Tag` (page header). Keep the two copies the same.

### The .plg must stay valid XML
`build.sh` checks this and fails if it isn't. Never write a literal `<` or `&` in CHANGES text. In inline
scripts, write `&&` as `&amp;&amp;`. Unraid reports a broken .plg only as a vague "XML parse error".

### MD5 changes on every build
The `.txz` is not reproducible: each `./build.sh` gives a new MD5. Always build last, put **that** MD5 into
the `pkgMD5` entity, and don't rebuild afterwards. On macOS, `md5sum`/`md5` output differs; take the hash
field, not the filename. The `.txz` is gitignored and published as a GitHub Release asset (`pkgURL`).

## Smoke test (mock Cert Warden)

`tests/smoke/run.sh` needs Docker and takes about 15 seconds once the test image is built. It runs the plugin
against a mock Cert Warden, using two containers on a private Docker network:
- `mock-certwarden.py` (Python stdlib) serves the two download endpoints at `https://certwarden.test:4055/certwarden`.
  It checks `X-API-Key` and logs each request to `requests.log` as `<type> <name> <status>` (never the key).
  The files it serves are read on every request, so `checks.sh` switches scenarios by copying files.
- `gen-certs.sh` makes a throwaway CA, the mock's TLS certificate, and the served scenarios: good, renewed,
  wrong name, expiring, and mismatched key.
- `checks.sh` builds the `.txz` from a copy of the repo, unpacks it to `/`, and configures and drives it through the real
  webGUI backend (`include/exec.php` under `php-cli`) and the CLI. `rc.nginx`, `notify` and `update_cron` are
  stubs that record their calls. It then covers test, install, unchanged, renewal, rollback, the refused certificates,
  HTTP 401/404, an untrusted TLS certificate and `CW_IP` pinning. It must end `RESULT: N passed, 0 failed`.

`mock-certwarden.py`, `gen-certs.sh` and `run.sh` are identical in all three certwarden-pull repos, so change them
in all three. `checks.sh` and the `Dockerfile` are per repo. Test names use reserved TLDs (`.test`) only.

## Checks before finishing

```bash
shellcheck source/certwarden-pull/usr/local/emhttp/plugins/certwarden-pull/scripts/certwarden-pull tests/smoke/*.sh
tests/smoke/run.sh               # Docker; must end "N passed, 0 failed"
./build.sh                       # also validates the .plg XML
# then update pkgMD5 in certwarden-pull.plg from the printed hash
```

PHP isn't checked locally. Lint it on the server (`php -l`) after deploying.

## Testing on a real Unraid server

Unraid's installer command is `plugin install <file.plg>` (there is no `installplg`). If the `.txz` with the
matching MD5 is already in `/boot/config/plugins/certwarden-pull/`, the installer uses it instead of
downloading, so you can test without a GitHub release:

```bash
scp certwarden-pull-<ver>-noarch.txz root@<unraid>:/boot/config/plugins/certwarden-pull/
scp certwarden-pull.plg root@<unraid>:/tmp/ && ssh root@<unraid> plugin install /tmp/certwarden-pull.plg
```

To redeploy the **same** version after a change, copy the new `.txz` and run
`upgradepkg --reinstall /boot/config/plugins/certwarden-pull/certwarden-pull-<ver>-noarch.txz`. Also copy the
updated `.plg` to `/boot/config/plugins/certwarden-pull.plg`, so the MD5 still matches at the next boot.

Safe checks:
- `certwarden-pull status`
- `certwarden-pull test`: downloads and verifies, installs nothing.
- `certwarden-pull run` when the cert is unchanged: it stops before touching nginx.
- The backend without a browser: `php -r '$_SERVER["REQUEST_METHOD"]="GET"; $_GET=["action"=>"status"]; include "exec.php";'`
  run from the plugin's `include/` dir. The CSRF check doesn't apply to the PHP CLI.

`run` with a **changed** cert reloads nginx on the live webGUI. Ask before triggering it on purpose.

After a page rename, an already-open browser tab still sends requests to the old `/plugins/<old>/...` path
and fails with "Primary script unknown" in `/var/log/nginx/error.log`. Open the new page URL; this isn't a bug.

## Git and releases

Releases are dated versions (`YYYY.MM.DD`, then `.1`, `.2` for more releases the same day). Follow
`.claude/agents/release-manager.md`. Keep `version` in the `.plg` and `VERSION` in `build.sh` in step. Every
version bump needs a CHANGES entry. Never force-push or rewrite tags.

GitHub Actions (`.github/workflows/`):
- `ci.yml` (push to main, pull requests): shellcheck, `php -l`, version check, build, plus a `smoke` job that
  runs `tests/smoke/run.sh`.
- `release.yml` (tag `v*`): checks the tag matches both versions, runs the smoke test, builds with GNU tar, sets `pkgMD5` on
  `main` if it differs, and publishes the Release with the `.txz` and `.plg`. A manual run is a dry run.
- The release `.txz` must come from the workflow. `build.sh` is reproducible only with GNU tar
  (sorted, fixed mtime from the commit, `xz -T1`), so a macOS build has a different MD5. Don't hand-set
  `pkgMD5` for a release, and don't upload a local `.txz` over the workflow's.
- Run the older shellcheck CI uses: it flags `A && B || C` (SC2015), which newer local versions may not.
