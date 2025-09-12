FROM nginx:alpine

# Provide a minimal nginx config and a test file at the ACME path
COPY nginx.conf /etc/nginx/conf.d/default.conf
RUN set -eux; \
    mkdir -p /usr/share/nginx/html/.well-known/acme-challenge; \
    printf "hello fucking world\n" > /usr/share/nginx/html/.well-known/acme-challenge/test; \
    printf "<!doctype html><title>ok</title>ok\n" > /usr/share/nginx/html/index.html

EXPOSE 80
