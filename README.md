# Coturn for Coolify

A Dockerized TURN server configuration designed for deployment on Coolify with automatic SSL certificate management.

## 1) Docker Compose Configuration

Paste this into your Coolify **Docker Compose** app. It references environment variables that you'll set in the Coolify UI.

```yaml
version: "3.9"

services:
  coturn:
    build: .
    container_name: coturn
    restart: unless-stopped

    # TURN ports (Traefik is NOT involved here)
    ports:
      - "3478:3478/udp"
      - "3478:3478/tcp"
      - "5349:5349/tcp"
      - "49160-49200:49160-49200/udp"

    # Expose port 80 internally for ACME HTTP-01 (Traefik routes only the challenge path)
    expose:
      - "80"

    # These are placeholders. Coolify will inject values from the UI.
    environment:
      TURN_DOMAIN: ${TURN_DOMAIN}
      PUBLIC_IP: ${PUBLIC_IP}
      REALM: ${REALM}
      TURN_USER: ${TURN_USER}
      TURN_PASS: ${TURN_PASS}
      AUTH_SECRET: ${AUTH_SECRET}

    volumes:
      - turn-certs:/certs

    labels:
      - "traefik.enable=true"
      # Route only the ACME challenge path over plain HTTP to this container:80
      - "traefik.http.routers.turn-acme.rule=PathPrefix(`/.well-known/acme-challenge/`)"
      - "traefik.http.routers.turn-acme.entrypoints=http"
      - "traefik.http.routers.turn-acme.priority=1000"
      - "traefik.http.services.turn-acme.loadbalancer.server.port=80"

volumes:
  turn-certs: {}
```

> If your Coolify proxy uses the external `coolify` network, add:
>
> ```yaml
> networks: [coolify]
> ...
> networks:
>   coolify: { external: true }
> ```

## 2) Repository Files

The repository contains minimal configuration that reads environment variables at runtime:

- **Dockerfile** - Base image setup with necessary tools
- **entrypoint.sh** - Runtime configuration and certificate management
- **turnserver.conf** - TURN server configuration template

## 3) Coolify Environment Variables

Set these in Coolify → App → **Environment Variables**:

### Required Variables

* `TURN_DOMAIN` - Your TURN server domain (e.g., `turn.example.com`)
* `PUBLIC_IP` - Your server's public IPv4 address
* `REALM` - Authentication realm (typically your base domain)

### Authentication (Choose One)

**Option A - Static Credentials:**
* `TURN_USER` - Username for authentication
* `TURN_PASS` - Password for authentication

**Option B - Dynamic Secret:**
* `AUTH_SECRET` - Long random string for dynamic authentication
* (Omit `TURN_USER` and `TURN_PASS` when using this option)

Mark passwords and secrets as **Secret** in Coolify to mask them.

### Optional Variables

- `ACME_SERVER` - Set to `letsencrypt` (default) or `letsencrypt_test` to use the Let's Encrypt staging environment while validating routing. Switch back to `letsencrypt` before production issuance.

## 4) Firewall Configuration

Open the following ports on your server:

* **3478/udp** - STUN/TURN
* **3478/tcp** - STUN/TURN
* **5349/tcp** - TURN over TLS
* **49160-49200/udp** - Media relay ports

## 5) Key Features

* **Zero Configuration in Repository** - All settings managed through Coolify environment variables
* **Automatic SSL Certificates** - Let's Encrypt HTTP-01 challenge via Traefik routing
* **ACME Server Toggle** - Set `ACME_SERVER` to `letsencrypt_test` to validate routing against staging, then switch back to `letsencrypt`
* **Auto-renewal** - Certificates renewed automatically with TURN server reload
* **No Host Dependencies** - Fully containerized with no systemd hooks or cloud-specific requirements
* **Flexible Authentication** - Supports both static credentials and dynamic secret modes

## How It Works

1. Traefik routes only ACME challenge requests (`/.well-known/acme-challenge/`) to the container's port 80
2. The container uses acme.sh to obtain and renew Let's Encrypt certificates
3. On first deploy, the entrypoint retries issuance for a few minutes; if it still can’t issue, coturn starts without TLS and a background loop keeps trying and reloads coturn on success
4. TURN server runs on standard ports (3478/5349) with automatic certificate reloading
5. All configuration is injected at runtime from Coolify environment variables

## Security Notes

* Never commit actual credentials or server IPs to the repository
* Use Coolify's secret management for sensitive values
* Ensure firewall rules are properly configured before deployment
* Consider using the dynamic secret mode for enhanced security
