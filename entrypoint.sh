#!/usr/bin/env bash
set -euo pipefail

: "${TURN_DOMAIN:?set TURN_DOMAIN}"
: "${PUBLIC_IP:?set PUBLIC_IP}"
: "${REALM:?set REALM}"

# ACME config
ACME_SERVER="${ACME_SERVER:-letsencrypt}"  # letsencrypt or letsencrypt_test
ACME_WEBROOT="/var/www"
ACME_HOME="/root/.acme.sh"
ACME_BIN="$ACME_HOME/acme.sh"

if [[ -z "${AUTH_SECRET:-}" && ( -z "${TURN_USER:-}" || -z "${TURN_PASS:-}" ) ]]; then
  echo "Set AUTH_SECRET (dynamic) OR TURN_USER + TURN_PASS (static)"; exit 1
fi

# Install acme.sh deterministically and set CA (avoid ZeroSSL/EAB and cron prechecks)
if [ ! -x "$ACME_BIN" ]; then
  mkdir -p "$ACME_HOME"
  curl -sfL https://github.com/acmesh-official/acme.sh/archive/master.tar.gz \
    | tar zx -C "$ACME_HOME" --strip-components 1
  "$ACME_BIN" --home "$ACME_HOME" --set-default-ca --server "$ACME_SERVER"
  "$ACME_BIN" --home "$ACME_HOME" --register-account -m "admin@${TURN_DOMAIN}" --server "$ACME_SERVER" || true
fi

mkdir -p /certs "$ACME_WEBROOT/.well-known/acme-challenge"

# Start a minimal HTTP server on :80 that serves the current ACME token content on any path
cat >/app/httpd.sh <<'EOSH'
#!/usr/bin/env sh
IFS='\n'
read -r request_line || exit 0
while read -r header && [ -n "$header" ]; do :; done
dir="${ACME_WEBROOT}/.well-known/acme-challenge"
file=$(ls -1 "$dir" 2>/dev/null | head -n1)
if [ -n "$file" ] && [ -s "$dir/$file" ]; then
  body=$(cat "$dir/$file")
  printf "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: %s\r\nConnection: close\r\n\r\n%s" "$(printf %s "$body" | wc -c)" "$body"
else
  printf "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
fi
EOSH
chmod +x /app/httpd.sh
socat -T 5 TCP-LISTEN:80,reuseaddr,fork EXEC:'/app/httpd.sh',pty,stderr &

# Try initial issue with retries before starting coturn, to avoid TLS-missing start
issue_once() {
  tmp=$(mktemp)
  set +e
  "$ACME_BIN" --home "$ACME_HOME" --issue \
    -d "$TURN_DOMAIN" \
    --webroot "$ACME_WEBROOT" \
    --key-file /certs/privkey.pem \
    --fullchain-file /certs/fullchain.pem \
    --server "$ACME_SERVER" \
    >"$tmp" 2>&1
  rc=$?
  cat "$tmp"
  if grep -qi "rateLimited\|too many failed authorizations" "$tmp"; then
    echo "Rate limited by Let's Encrypt. Backing off for 1 hour."
    sleep 3700
  fi
  rm -f "$tmp"
  set -e
  return $rc
}

if [ ! -s /certs/fullchain.pem ] || [ ! -s /certs/privkey.pem ]; then
  echo "Attempting initial certificate issuance for $TURN_DOMAIN ..."
  attempts=0
  max_attempts=3   # avoid hammering and hitting LE auth failure limits
  until issue_once; do
    attempts=$((attempts+1))
    if [ $attempts -ge $max_attempts ]; then
      echo "Initial issuance not ready after $attempts attempts; continuing without TLS. Will retry in background."
      break
    fi
    echo "Issue attempt $attempts failed; retrying in 10s..."
    sleep 10
  done
fi

# cron-style renew loop; HUP coturn on success
(
  # Background: if initial issuance failed above, keep trying with backoff until success then HUP; also do regular renewals
  # If certs missing, poll for issuance every 60s until success
  if [ ! -s /certs/fullchain.pem ] || [ ! -s /certs/privkey.pem ]; then
    delay=60
    while true; do
      if issue_once; then
        echo "Certificate obtained in background; reloading coturn."
        pkill -HUP -x turnserver || true
        break
      fi
      sleep "$delay"
      # back off up to 15 minutes between attempts
      if [ $delay -lt 900 ]; then delay=$((delay*2)); fi
    done
  fi
  # Regular cron-style renewal every 12h
  while true; do
    sleep 12h
    "$ACME_BIN" --cron --home "$ACME_HOME" --server "$ACME_SERVER" \
      && pkill -HUP -x turnserver || true
  done
) &

# apply env to config and run
cp /app/turnserver.conf /etc/turnserver.conf
sed -i -e "s#__PUBLIC_IP__#${PUBLIC_IP}#g" -e "s#__REALM__#${REALM}#g" /etc/turnserver.conf

if [[ -n "${AUTH_SECRET:-}" ]]; then
  sed -i \
    -e "s/^lt-cred-mech/# lt-cred-mech/" \
    -e "s|^# use-auth-secret|use-auth-secret|" \
    -e "s|^# static-auth-secret=.*|static-auth-secret=${AUTH_SECRET}|" \
    -e "s|^user=.*|# user=|" \
    /etc/turnserver.conf
else
  sed -i \
    -e "s|^lt-cred-mech|lt-cred-mech|" \
    -e "s|^user=.*|user=${TURN_USER}:${TURN_PASS}|" \
    -e "s|^# use-auth-secret|# use-auth-secret|" \
    -e "s|^# static-auth-secret=.*|# static-auth-secret=|" \
    /etc/turnserver.conf
fi

exec turnserver -c /etc/turnserver.conf --no-cli --log-file=stdout
