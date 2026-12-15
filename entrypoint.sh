#!/bin/sh
# Starts mcp-auth-proxy, which runs icloud-mcp as its stdio backend.
#
# If the container starts as root (the default), make sure /data belongs to the
# unprivileged app user, then drop to that user. A bind-mounted data folder on a
# NAS is usually owned by the NAS user, so this fixes it on first start. After
# that, /data already belongs to app and is left alone.
set -eu

APP_UID=10001
APP_GID=10001
DATA_DIR="${DATA_PATH:-/data}"

if [ "$(id -u)" = "0" ]; then
  if [ "$(stat -c %u "$DATA_DIR")" != "$APP_UID" ]; then
    chown "$APP_UID:$APP_GID" "$DATA_DIR"
  fi
  exec su-exec "$APP_UID:$APP_GID" /usr/local/bin/mcp-auth-proxy -- /usr/local/bin/icloud-mcp
fi

# Already running as a non-root user (for example `user:` in compose):
# /data must be writable by that user.
exec /usr/local/bin/mcp-auth-proxy -- /usr/local/bin/icloud-mcp
