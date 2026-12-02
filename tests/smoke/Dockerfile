# Image for the smoke test: runs the mock Cert Warden (python3) and the plugin (bash, curl, openssl, flock,
# and php-cli for the webGUI backend). Unraid itself isn't available as a container; the plugin only needs
# these tools.
FROM debian:trixie-slim
RUN apt-get -qq update \
 && apt-get -qq install -y --no-install-recommends bash curl openssl ca-certificates util-linux procps \
      python3 jq php-cli xz-utils >/dev/null \
 && rm -rf /var/lib/apt/lists/*
