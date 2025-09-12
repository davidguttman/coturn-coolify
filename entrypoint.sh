#!/usr/bin/env bash
set -euo pipefail

: "${TURN_DOMAIN:?set TURN_DOMAIN}"
: "${PUBLIC_IP:?set PUBLIC_IP}"
: "${REALM:?set REALM}"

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
  /root/.acme.sh/acme.sh --set-default-ca --server letsencrypt
  /root/.acme.sh/acme.sh --register-account -m "admin@${TURN_DOMAIN}" --server letsencrypt || true
fi

mkdir -p /certs

# Try initial issue with retries before starting coturn, to avoid TLS-missing start
issue_once() {
  ~/.acme.sh/acme.sh --issue \
    -d "$TURN_DOMAIN" \
    --standalone --httpport 80 \
    --key-file /certs/privkey.pem \
    --fullchain-file /certs/fullchain.pem \
    --server letsencrypt
}

if [ ! -s /certs/fullchain.pem ] || [ ! -s /certs/privkey.pem ]; then
  echo "Attempting initial certificate issuance for $TURN_DOMAIN ..."
  attempts=0
  max_attempts=30   # ~5 minutes total at 10s interval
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
# Background: if initial issuance failed above, keep trying until success then HUP; also do regular renewals
(
  # If certs missing, poll for issuance every 60s until success
  if [ ! -s /certs/fullchain.pem ] || [ ! -s /certs/privkey.pem ]; then
    while true; do
      if issue_once; then
        echo "Certificate obtained in background; reloading coturn."
        pkill -HUP -x turnserver || true
        break
      fi
      sleep 60
    done
  fi
  # Regular cron-style renewal every 12h
  while true; do
    sleep 12h
    ~/.acme.sh/acme.sh --cron --home ~/.acme.sh --server letsencrypt \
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
