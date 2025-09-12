#!/usr/bin/env sh
set -e

# Create the ACME challenge file at the expected path every start
mkdir -p /usr/share/nginx/html/.well-known/acme-challenge
printf "hello fucking world\n" > /usr/share/nginx/html/.well-known/acme-challenge/test

exec nginx -g 'daemon off;'

