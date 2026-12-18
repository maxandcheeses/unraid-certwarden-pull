<?php
/* certwarden-pull webGUI backend.
 *   GET  action=status            config (without API keys) + installed cert + recent log
 *   POST action=save              validate + write config, re-apply cron schedule
 *   POST action=clear-log         empty the plugin's log file (syslog is not touched)
 *   POST action=reveal            the saved API keys (show/hide toggle on the page)
 *   POST action=test|run          run the certwarden-pull script
 * POSTs need csrf_token (checked by Unraid's local_prepend.php before this file runs). */
header('Content-Type: application/json');

const PLUGIN  = 'certwarden-pull';
const CONF    = '/boot/config/plugins/certwarden-pull/certwarden-pull.cfg';
const SCRIPT  = '/usr/local/emhttp/plugins/certwarden-pull/scripts/certwarden-pull';
const LOG     = '/var/log/certwarden-pull.log';
const SECRETS = ['CW_CERT_APIKEY', 'CW_KEY_APIKEY'];
const SSL_CERTS = '/boot/config/ssl/certs';
const RESERVED_BUNDLE = SSL_CERTS . '/certificate_bundle.pem';   // Unraid keeps it for myunraid.net certs
const DEFAULTS = [
    'CW_HOST' => '', 'CW_PORT' => '4055', 'CW_IP' => '', 'CW_PATH' => '/certwarden', 'CW_CA_FILE' => '',
    'NAMES' => '', 'CW_CERT' => '', 'CW_CERT_APIKEY' => '', 'CW_KEY' => '', 'CW_KEY_APIKEY' => '',
    'MIN_VALID_HOURS' => '24', 'CERT_BUNDLE' => '',
    'RELOAD_NGINX' => 'yes', 'NOTIFY' => 'errors', 'SCHEDULE' => 'disabled',
];

function fail($msg, $code = 400) { http_response_code($code); echo json_encode(['error' => $msg]); exit; }

/* Same format the script reads: KEY="value" per line, parsed (never sourced/eval'd). */
function read_conf() {
    $c = DEFAULTS;
    foreach (@file(CONF, FILE_IGNORE_NEW_LINES) ?: [] as $line) {
        if (!preg_match('/^\s*([A-Z_]+)=(.*)$/', $line, $m) || !array_key_exists($m[1], DEFAULTS)) continue;
        $v = $m[2];
        if (preg_match('/^"(.*)"$/', $v, $q) || preg_match("/^'(.*)'$/", $v, $q)) $v = $q[1];
        $c[$m[1]] = $v;
    }
    if ($c['CERT_BUNDLE'] === RESERVED_BUNDLE) $c['CERT_BUNDLE'] = '';   // the old default, as the script does
    return $c;
}

/* Blank CERT_BUNDLE = <hostname>_unraid_bundle.pem, the file rc.nginx serves for a user-provided cert. */
function default_bundle() { return SSL_CERTS . '/' . gethostname() . '_unraid_bundle.pem'; }
function bundle_path($c) { return $c['CERT_BUNDLE'] !== '' ? $c['CERT_BUNDLE'] : default_bundle(); }

/* A cert other than myunraid.net's left in certificate_bundle.pem (Unraid warns about it), or null. */
function reserved_bundle_leftover() {
    if (!is_file(RESERVED_BUNDLE)) return null;
    $x = @openssl_x509_parse(@file_get_contents(RESERVED_BUNDLE));
    $cn = $x['subject']['CN'] ?? '';
    return preg_match('/\.myunraid\.net$/i', $cn) ? null : ['path' => RESERVED_BUNDLE, 'subject' => $cn];
}

function write_conf($c) {
    @mkdir(dirname(CONF), 0700, true);
    $out = '';
    foreach (DEFAULTS as $k => $_) $out .= $k . '="' . $c[$k] . "\"\n";
    $tmp = CONF . '.tmp';
    $old = umask(077);
    $ok = file_put_contents($tmp, $out) !== false && chmod($tmp, 0600) && rename($tmp, CONF);
    umask($old);
    if (!$ok) fail('could not write ' . CONF, 500);
}

function run_script($cmd) {
    exec(escapeshellarg(SCRIPT) . ' ' . escapeshellarg($cmd) . ' 2>&1', $out, $rc);
    return ['ok' => $rc === 0, 'output' => implode("\n", $out)];
}

function public_conf($c) {
    foreach (SECRETS as $k) { $c[$k . '_SET'] = $c[$k] !== ''; unset($c[$k]); }
    return $c;
}

function installed_cert($path) {
    if (!is_file($path)) return null;
    $x = @openssl_x509_parse(@file_get_contents($path));
    if (!$x) return ['error' => 'not a readable certificate'];
    $san = $x['extensions']['subjectAltName'] ?? '';
    return [
        'subject'  => $x['subject']['CN'] ?? '',
        'issuer'   => trim(($x['issuer']['O'] ?? '') . ' ' . ($x['issuer']['CN'] ?? '')),
        'names'    => array_values(array_filter(array_map(fn($s) => preg_replace('/^DNS:/', '', trim($s)), explode(',', $san)))),
        'notAfter' => date('Y-m-d H:i T', $x['validTo_time_t']),
        'daysLeft' => (int)floor(($x['validTo_time_t'] - time()) / 86400),
    ];
}

function recent_log($n = 100) {
    $lines = @file(LOG, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [];
    return array_slice($lines, -$n);
}

function status() {
    $c = read_conf();
    $missing = [];
    foreach (['CW_HOST', 'CW_PORT', 'NAMES', 'CW_CERT', 'CW_CERT_APIKEY', 'CW_KEY_APIKEY'] as $k) if ($c[$k] === '') $missing[] = $k;
    return [
        'config'    => public_conf($c),
        'missing'   => $missing,
        'installed' => installed_cert(bundle_path($c)),
        'bundlePath' => bundle_path($c),
        'defaultBundle' => default_bundle(),
        'reservedLeftover' => reserved_bundle_leftover(),
        'scheduled' => is_file('/boot/config/plugins/certwarden-pull/certwarden-pull.cron'),
        'log'       => recent_log(),
    ];
}

/* Field validation for save. Each returns the cleaned value or calls fail(). */
function v($c, $k, $re, $label, $allowEmpty = false) {
    $v = trim($_POST[$k] ?? $c[$k]);
    if ($v === '' && $allowEmpty) return '';
    if (!preg_match($re, $v)) fail("Invalid $label");
    return $v;
}

$action = $_GET['action'] ?? $_POST['action'] ?? 'status';
$post = $_SERVER['REQUEST_METHOD'] === 'POST';

if ($action === 'status') { echo json_encode(status()); exit; }
if (!$post) fail('POST required', 405);

if ($action === 'save') {
    $c = read_conf();
    $host = '/^(?=.{1,253}$)[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$/';
    $c['CW_HOST'] = v($c, 'CW_HOST', $host, 'Cert Warden host');
    $c['CW_PORT'] = v($c, 'CW_PORT', '/^\d{1,5}$/', 'port');
    if ((int)$c['CW_PORT'] < 1 || (int)$c['CW_PORT'] > 65535) fail('Invalid port');
    $c['CW_IP'] = trim($_POST['CW_IP'] ?? $c['CW_IP']);
    if ($c['CW_IP'] !== '' && !filter_var($c['CW_IP'], FILTER_VALIDATE_IP)) fail('Invalid pinned IP');
    $c['CW_PATH'] = v($c, 'CW_PATH', '#^(/[A-Za-z0-9._~-]+)*/?$#', 'base path', true);
    $c['CW_CA_FILE'] = v($c, 'CW_CA_FILE', '#^/[A-Za-z0-9._/-]+$#', 'CA file path', true);
    if ($c['CW_CA_FILE'] !== '' && !is_file($c['CW_CA_FILE'])) fail('CA file not found: ' . $c['CW_CA_FILE']);

    $names = preg_split('/[\s,]+/', strtolower(trim($_POST['NAMES'] ?? $c['NAMES'])), -1, PREG_SPLIT_NO_EMPTY);
    if (!$names) fail('At least one server name is required');
    foreach ($names as $n) if (!preg_match('/^(\*\.)?[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$/', $n)) fail("Invalid name: $n");
    $c['NAMES'] = implode(' ', array_unique($names));

    $c['CW_CERT'] = v($c, 'CW_CERT', '/^[A-Za-z0-9._-]+$/', 'certificate name');
    $c['CW_KEY']  = v($c, 'CW_KEY', '/^[A-Za-z0-9._-]+$/', 'private key name', true) ?: $c['CW_CERT'];
    foreach (SECRETS as $k) {               // blank = keep the stored key
        $v = trim($_POST[$k] ?? '');
        if ($v === '') continue;
        if (!preg_match('/^[\x21-\x7e]+$/', $v) || strpos($v, '"') !== false) fail("Invalid $k");
        $c[$k] = $v;
    }
    foreach (SECRETS as $k) if ($c[$k] === '') fail('Both API keys are required');

    $c['MIN_VALID_HOURS'] = v($c, 'MIN_VALID_HOURS', '/^\d{1,4}$/', 'minimum validity');
    $c['CERT_BUNDLE'] = v($c, 'CERT_BUNDLE', '#^/[A-Za-z0-9._/-]+\.pem$#', 'bundle path (absolute .pem path)', true);
    if (basename($c['CERT_BUNDLE']) === 'certificate_bundle.pem')
        fail('certificate_bundle.pem is reserved by Unraid for myunraid.net certificates - leave Bundle file blank');
    $c['RELOAD_NGINX'] = v($c, 'RELOAD_NGINX', '/^(yes|no)$/', 'reload setting');
    $c['NOTIFY'] = v($c, 'NOTIFY', '/^(none|errors|all)$/', 'notification setting');
    $c['SCHEDULE'] = preg_replace('/\s+/', ' ', v($c, 'SCHEDULE', '/^(disabled|[0-9*\/,-]+(\s+[0-9*\/,-]+){4})$/', 'cron schedule'));

    write_conf($c);
    $r = run_script('apply-schedule');
    echo json_encode(['saved' => true, 'schedule' => $r] + status());
    exit;
}

if ($action === 'clear-log') {
    if (is_file(LOG) && file_put_contents(LOG, '') === false) fail('could not clear ' . LOG, 500);
    echo json_encode(status());
    exit;
}

if ($action === 'reveal') {   // POST + csrf only: the saved API keys, for the page's show/hide toggle
    echo json_encode(array_intersect_key(read_conf(), array_flip(SECRETS)));
    exit;
}

if ($action === 'test' || $action === 'run') {
    $r = run_script($action);
    echo json_encode($r + status());
    exit;
}

fail('unknown action');
