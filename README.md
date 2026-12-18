# Cert Warden Pull (Unraid plugin: `certwarden-pull`)

Pulls this server's TLS certificate from [Cert Warden](https://www.certwarden.com/) and installs it as
the Unraid webGUI certificate. Converted from the `cert-pull` User Script.

Maintainer: **Maxwell Luong** ([GitHub](https://github.com/maxandcheeses/unraid-certwarden-pull))

<a href="https://www.buymeacoffee.com/maxwellluong"><img src="https://img.buymeacoffee.com/button-api/?text=Buy%20me%20an%20automation%20device&emoji=%F0%9F%A4%96&slug=maxwellluong&button_colour=FFDD00&font_colour=000000&font_family=Cookie&outline_colour=000000&coffee_colour=ffffff" alt="Buy me an automation device"></a>

![Status, test result and Cert Warden settings](docs/screenshots/status.png)

Every run:

1. Downloads the certificate (with chain) and the private key **separately**, each with its own Cert
   Warden API key, from `https://<host>:<port><base path>/api/v1/download/{certificates,privatekeys}/<name>`.
   Only HTTPS is used. Cert Warden's certificate is verified against the host name, using the system
   CAs or a CA file you choose. You can also pin the connection to an IP address.
2. Validates it: it is a certificate, it covers **all** configured server names, it has at least
   *N* hours of validity left, and the key matches it.
3. Compares its fingerprint with the installed bundle. If they match, it stops.
4. Writes cert + chain + key to the bundle file (default `/boot/config/ssl/certs/<hostname>_unraid_bundle.pem`)
   and runs `rc.nginx reload`. If the reload fails, the previous bundle is restored.

## Install

**Community Applications (recommended):** open the **Apps** tab, search for **Cert Warden Pull** and click
**Install**. Updates then show up on the Plugins page like any other plugin.

**Manually, by URL:** **Plugins → Install Plugin**, then paste:
```
https://raw.githubusercontent.com/maxandcheeses/unraid-certwarden-pull/main/certwarden-pull.plg
```

**Without GitHub:** copy the `.txz` to `/boot/config/plugins/certwarden-pull/` and the `.plg` anywhere
on the server, then run `plugin install /path/to/certwarden-pull.plg`. The installer finds the package with
the matching MD5 and does not download anything.

## Uninstall

Remove it from the Plugins page. This removes the package, the cron entry and the CLI link. Your
settings stay in `/boot/config/plugins/certwarden-pull/certwarden-pull.cfg`, so a reinstall picks them up.
Delete that folder to remove them too.

## Configuration

Everything is set in **Settings → User Utilities → Cert Warden Pull**. Nothing is hardcoded:

![Server certificate, install and schedule settings](docs/screenshots/settings.png)

| Setting | Config key | Default |
|---|---|---|
| Cert Warden host name | `CW_HOST` | (required) |
| HTTPS port | `CW_PORT` | `4055` |
| Base path | `CW_PATH` | `/certwarden` |
| Pin to IP | `CW_IP` | blank (use DNS) |
| Custom CA file | `CW_CA_FILE` | blank (system CAs) |
| Server name(s) | `NAMES` | (required) |
| Certificate name / API key | `CW_CERT` / `CW_CERT_APIKEY` | (required) |
| Private key name / API key | `CW_KEY` / `CW_KEY_APIKEY` | key name = certificate name |
| Bundle file | `CERT_BUNDLE` | blank = `/boot/config/ssl/certs/<hostname>_unraid_bundle.pem` |
| Reload nginx | `RELOAD_NGINX` | `yes` |
| Minimum validity (hours) | `MIN_VALID_HOURS` | `24` |
| Unraid notifications | `NOTIFY` | `errors` (`all`, `none`) |
| Schedule | `SCHEDULE` | `disabled`, or a 5-field cron expression |

### Bundle file and Unraid's SSL settings

Unraid reserves `certificate_bundle.pem` for myunraid.net certificates and warns about anything else in it, so
the plugin doesn't use that file. By default it writes `<hostname>_unraid_bundle.pem`, the file Unraid serves
for a user-provided certificate:

- Set **Settings → Management Access → Use SSL/TLS** to **Yes**.
- The certificate must cover the server name plus Local TLD (for example `tower.local`, or a wildcard whose
  `*` stands for the server name). Otherwise Unraid deletes the file on the next nginx reload and makes a
  self-signed certificate. The plugin checks this and refuses such a certificate.
- An older version of this plugin wrote to `certificate_bundle.pem`. If one is still there, the page and
  `certwarden-pull status` say so. Delete it under Management Access to clear Unraid's warning.

Settings are stored in `/boot/config/plugins/certwarden-pull/certwarden-pull.cfg` (mode 600, `KEY="value"` lines).
The file is parsed, never sourced. Status responses never include the API keys. The eye button next to a key field shows it; on an empty field it fetches the saved key. Leave a key
field blank to keep the saved key. The schedule is installed through Unraid's own plugin cron
mechanism (`certwarden-pull.cron` + `update_cron`).

Runs and tests are logged to `/var/log/certwarden-pull.log`, keeping the last 1000 lines. The file is in RAM, so it
is cleared on reboot. The page shows it newest first, and **Clear** empties it. Every entry also goes to syslog
(tag `certwarden-pull`), and Clear does not touch syslog.

![Recent log](docs/screenshots/log.png)

The screenshots use dummy data.

If `/boot/config/cert-pull/cert-pull.conf` exists from the old User Script, the first install
imports it and leaves the original file in place.

## Command line

```
certwarden-pull run              # fetch, validate, install if changed
certwarden-pull test             # fetch + validate only
certwarden-pull status           # summary (no secrets) + installed cert
certwarden-pull setup            # interactive config (API keys read hidden)
cat /var/log/certwarden-pull.log     # also in syslog, tag certwarden-pull
```

## Files

```
certwarden-pull.plg                    - plugin installer manifest
build.sh                         - packages source/ into the .txz
source/certwarden-pull/usr/local/emhttp/plugins/certwarden-pull/
  CertWardenPull.page                  - Settings page (status, config, schedule, test/run, log)
  include/exec.php               - status/save/test/run endpoint
  scripts/certwarden-pull              - the puller (also linked as /usr/local/sbin/certwarden-pull)
  README.md                      - shown on the Plugins page
```

## Build and release

`./build.sh` builds `certwarden-pull-<version>-noarch.txz` and prints its MD5. The `.txz` is gitignored.

Releases are built by GitHub Actions. Bump `VERSION` in `build.sh` and `version` in the `.plg`, add a CHANGES
entry, push, then push the tag `v<version>`. The **Release** workflow builds the package reproducibly, writes
its MD5 into `pkgMD5` in the `.plg` on `main` (a `Set pkgMD5` commit from github-actions), and publishes a
GitHub Release with the `.txz` and `.plg`, which `pkgURL` points at. Running the workflow by hand is a dry
run: it builds and keeps the files as a workflow artifact. The **CI** workflow runs shellcheck, `php -l`, the
build and the smoke test on every push and pull request.

`tests/smoke/run.sh` (needs Docker) installs the plugin in a container and runs it against a mock Cert Warden in
a second container: install, renewal, nginx rollback, refused certificates, API errors and IP pinning.
