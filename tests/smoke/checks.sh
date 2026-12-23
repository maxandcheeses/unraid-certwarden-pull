#!/bin/bash
# Runs in the app container (see run.sh). Builds the .txz from a copy of the repo, installs it the way the
# .plg does, configures it through the webGUI backend (include/exec.php) and pulls from the mock Cert
# Warden at certwarden.test:4055. Unraid's own scripts (rc.nginx, notify, update_cron) are stubs that
# record their calls in /smoke.
set -uo pipefail
NAME=certwarden-pull
PLUG=/usr/local/emhttp/plugins/$NAME
CFG=/boot/config/plugins/$NAME/$NAME.cfg
CRON=/boot/config/plugins/$NAME/$NAME.cron
BUNDLE=/boot/config/ssl/certs/smoke_bundle.pem   # explicit path: no hostname check
DEFAULT=/boot/config/ssl/certs/certificate_bundle.pem
AUTO=/boot/config/ssl/certs/$(hostname)_unraid_bundle.pem
PKI=/smoke/pki MOCK=/smoke/mock
pass=0 fail=0

check() {  # description command...
  if "${@:2}"; then pass=$((pass + 1)); echo "ok   - $1"; else fail=$((fail + 1)); echo "FAIL - $1"; fi
}
has() { grep -q -- "$2" <<<"$1"; }
lacks() { ! grep -q -- "$2" <<<"$1"; }
serve() {  # scenario: what the mock returns for cert/key "node"
  cp "$PKI/$1/fullchain.pem" "$MOCK/certificates/node.pem"
  cp "$PKI/$1/privkey.pem" "$MOCK/privatekeys/node.pem"
  : > "$MOCK/requests.log"
}
fp() { openssl x509 -in "$1" -noout -fingerprint -sha256 2>/dev/null; }
requests() { tr '\n' ';' < "$MOCK/requests.log"; }
php_call() {  # GET|POST action [KEY=VALUE ...] -> the backend's JSON
  # shellcheck disable=SC2016 # PHP code, not shell
  (cd "$PLUG/include" && php -d display_errors=stderr -r '
    $q = ["action" => $argv[2]];
    foreach (array_slice($argv, 3) as $kv) { [$k, $v] = explode("=", $kv, 2); $q[$k] = $v; }
    $_SERVER["REQUEST_METHOD"] = $argv[1];
    if ($argv[1] === "POST") $_POST = $q; else $_GET = $q;
    include "exec.php";' -- "$@")
}
cli() { out=$("$NAME" "$@" 2>&1); rc=$?; }
web() { json=$(php_call POST "$@"); out=$(jq -r '.output // .error // ""' <<<"$json"); }

# ---------------------------------------------------------------- install, as the .plg does
cp -r /repo /tmp/build && rm -rf /tmp/build/.git
(cd /tmp/build && ./build.sh >/dev/null) || { echo "FAIL - build.sh"; exit 1; }
tar -xJf /tmp/build/$NAME-*-noarch.txz -C /
ln -sf "$PLUG/scripts/$NAME" /usr/local/sbin/$NAME
mkdir -p /etc/rc.d /usr/local/emhttp/webGui/scripts /boot/config/plugins/$NAME
cat > /etc/rc.d/rc.nginx <<'EOF'
#!/bin/sh
echo "$1" >> /smoke/nginx.calls
[ "$1" != status ] || [ ! -f /smoke/nginx.broken ]
EOF
printf '#!/bin/sh\necho "$*" >> /smoke/notify.calls\n' > /usr/local/emhttp/webGui/scripts/notify
printf '#!/bin/sh\necho update_cron >> /smoke/cron.calls\n' > /usr/local/sbin/update_cron
chmod 755 /etc/rc.d/rc.nginx /usr/local/emhttp/webGui/scripts/notify /usr/local/sbin/update_cron
touch /smoke/nginx.calls /smoke/notify.calls /smoke/cron.calls
check "package installed" test -x "$PLUG/scripts/$NAME" -a -f "$PLUG/include/exec.php"

# ---------------------------------------------------------------- configure through the webGUI backend
web save CW_HOST=certwarden.test CW_PORT=4055 CW_IP= CW_PATH=/certwarden CW_CA_FILE=$PKI/ca.crt \
  "NAMES=node.smoke.test alt.smoke.test" CW_CERT=node CW_KEY= CW_CERT_APIKEY=smoke-cert-key \
  CW_KEY_APIKEY=smoke-privkey-key MIN_VALID_HOURS=24 CERT_BUNDLE=$BUNDLE RELOAD_NGINX=yes NOTIFY=errors \
  "SCHEDULE=0 5 * * *"
check "save: accepted, nothing missing" test "$(jq -c '[.saved, .missing]' <<<"$json")" = '[true,[]]'
check "save: config is root-only (600)" test "$(stat -c %a "$CFG")" = 600
check "save: cron entry written" grep -q "^0 5 \* \* \* $PLUG/scripts/$NAME run" "$CRON"
check "save: update_cron called" grep -q update_cron /smoke/cron.calls
json=$(php_call GET status)
check "status: API keys not sent" lacks "$json" "smoke-cert-key\|smoke-privkey-key"
check "status: keys reported as set" test "$(jq -c '[.config.CW_CERT_APIKEY_SET, .config.CW_KEY_APIKEY_SET]' <<<"$json")" = '[true,true]'

# ---------------------------------------------------------------- test (download + verify, no install)
serve good
web test
check "test: OK" has "$out" "^OK - certificate and key downloaded"
check "test: called both endpoints with valid keys" test "$(requests)" = "certificates node 200;privatekeys node 200;"
check "test: nothing installed" test ! -e "$BUNDLE"

# ---------------------------------------------------------------- run: install, unchanged, renewal
serve good
web run
check "run: installed" has "$out" "^installed node.smoke.test alt.smoke.test"
check "run: bundle holds the served cert" test "$(fp "$BUNDLE")" = "$(fp "$PKI/good/cert.pem")"
check "run: bundle holds the key" grep -q "PRIVATE KEY" "$BUNDLE"
check "run: bundle is 600" test "$(stat -c %a "$BUNDLE")" = 600
check "run: nginx reloaded and checked" test "$(tr '\n' ' ' < /smoke/nginx.calls)" = "reload status "
check "run: no notification (NOTIFY=errors)" test ! -s /smoke/notify.calls
check "status: shows the installed cert" test "$(php_call GET status | jq -r '.installed.names | join(" ")')" = "node.smoke.test alt.smoke.test"

serve good; : > /smoke/nginx.calls
cli run
check "run again: unchanged" has "$out" "^unchanged"
check "run again: nginx not touched" test ! -s /smoke/nginx.calls

serve renewed
cli run
check "renewal: installed" test $rc = 0
check "renewal: bundle holds the renewed cert" test "$(fp "$BUNDLE")" = "$(fp "$PKI/renewed/cert.pem")"

# ---------------------------------------------------------------- nginx fails -> rolled back
serve good; touch /smoke/nginx.broken
cli run
check "nginx broken: run fails" test $rc = 1
check "nginx broken: previous state restored" has "$out" "previous state restored"
check "nginx broken: bundle still the renewed cert" test "$(fp "$BUNDLE")" = "$(fp "$PKI/renewed/cert.pem")"
check "nginx broken: alert notification" grep -q -- "-i alert" /smoke/notify.calls
rm -f /smoke/nginx.broken

# ---------------------------------------------------------------- bad certificates are refused
for case in "wrongsan:cert does not cover node.smoke.test" "expiring:cert expires within 24h" \
            "mismatch:key does not match cert"; do
  serve "${case%%:*}"
  cli run
  check "${case%%:*}: refused ($rc)" has "$out" "REJECT: ${case#*:}"
  check "${case%%:*}: bundle untouched" test "$(fp "$BUNDLE")" = "$(fp "$PKI/renewed/cert.pem")"
done

# ---------------------------------------------------------------- Cert Warden refuses or can't be trusted
serve good
web save CW_CERT_APIKEY=wrong-key
web test
check "wrong API key: HTTP 401" has "$out" "certificates/node -> HTTP 401"
check "wrong API key: mock saw 401" grep -q "certificates node 401" "$MOCK/requests.log"
web save CW_CERT_APIKEY=smoke-cert-key CW_CERT=missing
web test
check "unknown cert name: HTTP 404" has "$out" "certificates/missing -> HTTP 404"
web save CW_CERT=node CW_CA_FILE=
web test
check "untrusted TLS cert: refused" has "$out" "unreachable or TLS failed"

# ---------------------------------------------------------------- CW_IP pins a name DNS can't resolve
web save CW_CA_FILE=$PKI/ca.crt CW_HOST=pinned.certwarden.test CW_IP="$CW_MOCK_IP"
web test
check "pinned IP: OK via --resolve" has "$out" "^OK"

# ---------------------------------------------------------------- default bundle: certificate_bundle.pem
printf 'NAME="smoke-node"\r\nLOCAL_TLD="lan"\r\n' > /boot/config/ident.cfg   # not covered by the cert: must not matter
echo self-signed > "$AUTO"
serve good
for b in "" "$DEFAULT"; do   # blank, and the path saved explicitly
  rm -f "$DEFAULT"
  web save CERT_BUNDLE="$b"
  check "default bundle (${b:-blank}): save accepted" test "$(jq -r .saved <<<"$json")" = true
  check "default bundle (${b:-blank}): page shows it" test "$(jq -r .bundlePath <<<"$json")" = "$DEFAULT"
  cli status
  check "default bundle (${b:-blank}): CLI shows it" has "$out" "bundle: $DEFAULT"
  cli run
  check "default bundle (${b:-blank}): installed ($rc)" test "$(fp "$DEFAULT")" = "$(fp "$PKI/good/cert.pem")"
done
check "default bundle: Unraid's self-signed bundle untouched" test "$(cat "$AUTO")" = self-signed
rm -f "$AUTO"

# ---------------------------------------------------------------- explicit <hostname>_unraid_bundle.pem
web save CERT_BUNDLE="$AUTO"
printf 'NAME="smoke-node"\r\nLOCAL_TLD="smoke.test"\r\n' > /boot/config/ident.cfg
serve good
cli run
check "hostname bundle: cert without $(hostname).smoke.test refused" has "$out" "REJECT: cert does not cover $(hostname).smoke.test"
check "hostname bundle: nothing written" test ! -e "$AUTO"

d=$PKI/hostcert; mkdir -p "$d"   # node names plus *.smoke.test, which Unraid reads as smoke-node.smoke.test
openssl req -newkey rsa:2048 -nodes -keyout "$d/privkey.pem" -subj /CN=node.smoke.test -out "$d/req.csr" 2>/dev/null
openssl x509 -req -in "$d/req.csr" -CA "$PKI/ca.crt" -CAkey "$PKI/ca.key" -CAcreateserial -days 30 -out "$d/cert.pem" \
  -extfile <(echo "subjectAltName=DNS:node.smoke.test,DNS:alt.smoke.test,DNS:*.smoke.test") 2>/dev/null
cat "$d/cert.pem" "$PKI/ca.crt" > "$d/fullchain.pem"
serve hostcert
cli run
check "hostname bundle: wildcard cert installed ($rc)" test "$(fp "$AUTO")" = "$(fp "$d/cert.pem")"
check "hostname bundle: default bundle left alone" test "$(fp "$DEFAULT")" = "$(fp "$PKI/good/cert.pem")"

# ---------------------------------------------------------------- schedule off
web save SCHEDULE=disabled
check "schedule disabled: cron entry removed" test ! -e "$CRON"

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
