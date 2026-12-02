#!/bin/sh
# Smoke test against a mock Cert Warden. Needs Docker; never touches a real server or device.
#   1. builds the test image (tests/smoke/Dockerfile)
#   2. makes a throwaway PKI in a Docker volume (gen-certs.sh)
#   3. starts the mock Cert Warden (mock-certwarden.py) in its own container on a private network,
#      reachable as certwarden.test:4055
#   4. runs checks.sh in a second container: it installs this repo's package, points it at the mock and
#      runs the real download/validate/install paths
# Keep this file the same in all certwarden-pull repos; checks.sh and the Dockerfile are per repo.
set -eu
cd "$(dirname "$0")/../.."
repo=$(basename "$PWD")
id=cwp-smoke-$$
img=cwp-smoke-$repo

cleanup() {
  docker rm -f "$id-cw" >/dev/null 2>&1 || true
  docker network rm "$id" >/dev/null 2>&1 || true
  docker volume rm "$id" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM

docker build -q -t "$img" tests/smoke >/dev/null
docker volume create "$id" >/dev/null
docker network create "$id" >/dev/null
docker run --rm -v "$id:/smoke" -v "$PWD/tests/smoke:/t:ro" "$img" bash /t/gen-certs.sh

docker run -d --name "$id-cw" --network "$id" --network-alias certwarden.test \
  -v "$id:/smoke" -v "$PWD/tests/smoke:/t:ro" "$img" python3 /t/mock-certwarden.py >/dev/null
i=0
until docker exec "$id-cw" test -f /smoke/mock/ready 2>/dev/null; do
  i=$((i + 1))
  if [ $i -gt 50 ]; then echo "mock Cert Warden did not start:"; docker logs "$id-cw"; exit 1; fi
  sleep 0.2
done
cw_ip=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$id\").IPAddress}}" "$id-cw")

docker run --rm --network "$id" --hostname smoke-node -e CW_MOCK_IP="$cw_ip" \
  -v "$id:/smoke" -v "$PWD:/repo:ro" "$img" bash /repo/tests/smoke/checks.sh
