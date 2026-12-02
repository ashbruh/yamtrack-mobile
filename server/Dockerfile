# Yamtrack Mobile API sidecar.
#
# Built FROM the official Yamtrack image so it runs exactly the same code,
# models and provider integrations as your main Yamtrack container. Keep
# YAMTRACK_VERSION in sync with the tag your main container uses.
ARG YAMTRACK_VERSION=latest
FROM ghcr.io/fuzzygrim/yamtrack:${YAMTRACK_VERSION}

COPY yamtrack_api /yamtrack/yamtrack_api

ENV DJANGO_SETTINGS_MODULE=yamtrack_api.settings \
    HOME=/tmp \
    API_PORT=8001 \
    API_WORKERS=2

EXPOSE 8001

# Run as Yamtrack's own user (uid/gid 1000, the PUID/PGID default) so files
# written to the shared SQLite volume keep the ownership Yamtrack expects.
# Override with `user:` in compose if your PUID/PGID differ.
RUN mkdir -p /yamtrack/db && chown 1000:1000 /yamtrack/db
USER 1000:1000

HEALTHCHECK --interval=60s --timeout=10s --start-period=20s --retries=3 \
    CMD wget --no-verbose --tries=1 -O /dev/null http://127.0.0.1:${API_PORT}/api/v1/ping || exit 1

# No migrations and no supervisord: the main container owns the database
# schema, nginx and Celery. This container only serves the JSON API.
CMD ["sh", "-c", "exec gunicorn --bind 0.0.0.0:${API_PORT} --workers ${API_WORKERS} --threads 4 --timeout 120 --keep-alive 75 --access-logfile - yamtrack_api.wsgi:application"]
