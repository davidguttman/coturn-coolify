#!/usr/bin/env bash
set -euo pipefail

: "${TURN_DOMAIN:?set TURN_DOMAIN}"
: "${PUBLIC_IP:?set PUBLIC_IP}"
: "${REALM:?set REALM}"

if [[ -z "${AUTH_SECRET:-}" && ( -z "${TURN_USER:-}" || -z "${TURN_PASS:-}" ) ]]; then
  echo "Set AUTH_SECRET (dynamic) OR TURN_USER + TURN_PASS (static)"; exit 1
fi

# install acme.sh once, use LE (tolerate missing cron by forcing install)
if [ ! -x /root/.acme.sh/acme.sh ]; then
  ( curl -s https://get.acme.sh | sh -s email="admin@${TURN_DOMAIN}" ) || true
  if [ ! -x /root/.acme.sh/acme.sh ]; then
    mkdir -p /root/.acme.sh
    curl -sfL https://github.com/acmesh-official/acme.sh/archive/master.tar.gz \
      | tar zx -C /root/.acme.sh --strip-components 1
    /root/.acme.sh/acme.sh --install --home /root/.acme.sh \
      --accountemail "admin@${TURN_DOMAIN}" --force
  fi
  /root/.acme.sh/acme.sh --set-default-ca --server letsencrypt
fi

mkdir -p /certs

# Issue (or noop if already valid). Traefik routes ONLY the challenge path to :80 here.
~/.acme.sh/acme.sh --issue \
  -d "$TURN_DOMAIN" \
  --standalone --httpport 80 \
  --key-file /certs/privkey.pem \
  --fullchain-file /certs/fullchain.pem || true

# cron-style renew loop; HUP coturn on success
( while true; do
    sleep 12h
    ~/.acme.sh/acme.sh --cron --home ~/.acme.sh --server letsencrypt \
      && pkill -HUP -x turnserver || true
  done ) &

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
