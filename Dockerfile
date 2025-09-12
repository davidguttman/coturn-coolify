FROM coturn/coturn:latest

# Make sure we’re root for package installs
USER root

# Install tools needed for acme.sh standalone mode.
# Works on Debian/Ubuntu images; falls back to Alpine if the base ever changes.
RUN set -eux; \
    if command -v apt-get >/dev/null 2>&1; then \
      mkdir -p /var/lib/apt/lists/partial; \
      apt-get update; \
      apt-get install -y --no-install-recommends curl ca-certificates bash socat procps coreutils busybox; \
      rm -rf /var/lib/apt/lists/*; \
    elif command -v apk >/dev/null 2>&1; then \
      apk add --no-cache curl bash socat ca-certificates procps coreutils; \
      update-ca-certificates; \
    else \
      echo "No supported package manager found"; exit 1; \
    fi

WORKDIR /app
COPY entrypoint.sh /app/entrypoint.sh
COPY turnserver.conf /app/turnserver.conf
RUN chmod +x /app/entrypoint.sh

# Port 80 is only for ACME HTTP-01 handled inside the container via Traefik path routing
EXPOSE 80
ENTRYPOINT ["/app/entrypoint.sh"]
