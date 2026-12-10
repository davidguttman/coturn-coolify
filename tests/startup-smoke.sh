#!/usr/bin/env bash
# Local Docker smoke test; no published ports or real credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
image="${1:-coturn-relay-ttl-fix:local}"
bash -n entrypoint.sh start.sh

docker build --tag "$image" .
for mode in rest static; do
  auth=(--env TURN_USER=synthetic-user --env TURN_PASS=synthetic-password)
  if [[ "$mode" == rest ]]; then
    # Supplying both verifies that REST authentication still takes precedence.
    auth+=(--env AUTH_SECRET=synthetic-rest-secret)
  fi
  docker run --rm --network none --pids-limit 256 --cpus 1 --memory 256m \
    --env PUBLIC_IP=192.0.2.1 --env REALM=smoke.invalid \
    --env "TEST_MODE=$mode" "${auth[@]}" \
    --entrypoint /bin/bash "$image" -ceu '
      set +e
      timeout --signal=TERM --kill-after=2 5 /app/entrypoint.sh > /tmp/startup.log 2>&1
      rc=$?
      set -e
      cat /tmp/startup.log
      test "$rc" -eq 124
      grep -q "Coturn-4.19.2" /tmp/startup.log
      grep -q "Relay ports initialization done" /tmp/startup.log
      grep -q "All worker threads joined" /tmp/startup.log
      if grep -Ei "ERROR|BAD CONFIGURATION|unknown option|unrecognized option|deprecated" /tmp/startup.log; then
        exit 1
      fi
      config=/etc/turnserver.conf
      for line in listening-ip=0.0.0.0 external-ip=192.0.2.1 realm=smoke.invalid \
        listening-port=3478 min-port=49160 max-port=49200 fingerprint stale-nonce \
        no-multicast-peers pidfile=/var/run/turnserver.pid; do
        grep -Fxq "$line" "$config"
      done
      ! grep -Eq "^(cli|allow-loopback-peers|no-cli|no-loopback-peers)(=|$)" "$config"
      ! grep -q "__PUBLIC_IP__\|__REALM__\|changeme" "$config"
      if [[ "$TEST_MODE" == rest ]]; then
        grep -Fxq use-auth-secret "$config"
        grep -Fxq static-auth-secret=synthetic-rest-secret "$config"
        ! grep -Eq "^(lt-cred-mech|user=)" "$config"
      else
        grep -Fxq lt-cred-mech "$config"
        grep -Fxq user=synthetic-user:synthetic-password "$config"
        ! grep -Eq "^(use-auth-secret|static-auth-secret=)" "$config"
      fi
      echo "PASS: $TEST_MODE config accepted; bounded startup and clean shutdown"
    '
done
