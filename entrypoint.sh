#!/usr/bin/env bash
set -euo pipefail

: "${PUBLIC_IP:?set PUBLIC_IP}"
: "${REALM:?set REALM}"

if [[ -z "${AUTH_SECRET:-}" && ( -z "${TURN_USER:-}" || -z "${TURN_PASS:-}" ) ]]; then
  echo "Set AUTH_SECRET (dynamic) OR TURN_USER + TURN_PASS (static)" >&2
  exit 1
fi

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

