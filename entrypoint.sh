#!/usr/bin/env bash
set -euo pipefail

: "${TURN_DOMAIN:?set TURN_DOMAIN}"
: "${PUBLIC_IP:?set PUBLIC_IP}"
: "${REALM:?set REALM}"

# ACME config
ACME_SERVER="${ACME_SERVER:-letsencrypt}"  # letsencrypt or letsencrypt_test
ACME_WEBROOT="/var/www"

if [[ -z "${AUTH_SECRET:-}" && ( -z "${TURN_USER:-}" || -z "${TURN_PASS:-}" ) ]]; then
  echo "Set AUTH_SECRET (dynamic) OR TURN_USER + TURN_PASS (static)"; exit 1
fi

# Install acme.sh deterministically and set Let's Encrypt as CA (avoid ZeroSSL/EAB)
if [ ! -x /root/.acme.sh/acme.sh ]; then
  mkdir -p /root/.acme.sh
  curl -sfL https://github.com/acmesh-official/acme.sh/archive/master.tar.gz \
    | tar zx -C /root/.acme.sh --strip-components 1
  /root/.acme.sh/acme.sh --install --home /root/.acme.sh \
    --accountemail "admin@${TURN_DOMAIN}" --force
  /root/.acme.sh/acme.sh --set-default-ca --server "$ACME_SERVER"
  /root/.acme.sh/acme.sh --register-account -m "admin@${TURN_DOMAIN}" --server "$ACME_SERVER" || true
fi

mkdir -p /certs "$ACME_WEBROOT/.well-known/acme-challenge"

# Start a tiny static HTTP server to serve webroot consistently on :80
# This avoids proxy path-mangling issues with ephemeral standalone servers
busybox httpd -f -p 80 -h "$ACME_WEBROOT" &

# Try initial issue with retries before starting coturn, to avoid TLS-missing start
issue_once() {
  tmp=$(mktemp)
  set +e
  ~/.acme.sh/acme.sh --issue \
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
    ~/.acme.sh/acme.sh --cron --home ~/.acme.sh --server "$ACME_SERVER" \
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
