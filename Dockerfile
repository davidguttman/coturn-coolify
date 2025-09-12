FROM coturn/coturn:latest
RUN apt-get update && apt-get install -y --no-install-recommends curl ca-certificates bash coreutils \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY entrypoint.sh /app/entrypoint.sh
COPY turnserver.conf /app/turnserver.conf
RUN chmod +x /app/entrypoint.sh
EXPOSE 80
ENTRYPOINT ["/app/entrypoint.sh"]
