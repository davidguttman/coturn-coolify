FROM coturn/coturn:4.19.2-r0

USER root
WORKDIR /app

COPY entrypoint.sh /app/entrypoint.sh
COPY turnserver.conf /app/turnserver.conf
RUN chmod +x /app/entrypoint.sh

ENTRYPOINT ["/app/entrypoint.sh"]
