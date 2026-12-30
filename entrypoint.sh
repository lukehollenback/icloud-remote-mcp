#!/bin/sh
# Starts mcp-auth-proxy, which runs icloud-mcp as its stdio backend, as a
# non-root user that can write to the data folder.
#
# Which user, when the container starts as root (the default):
#   1. PUID/PGID, if set in .env.
#   2. Otherwise whoever owns the data folder. A folder you create on a NAS
#      belongs to your NAS account, and on Synology only accounts named in the
#      folder's ACL can write to it, so running as its owner is what works.
#   3. If root owns it (for example Docker created it), it's handed to the
#      built-in app user (uid 10001).
# The container never runs the servers as root.
set -eu

APP_UID=10001
APP_GID=10001
DATA_DIR="${DATA_PATH:-/data}"
# tini starts after the switch to the non-root user. As root it couldn't pass on Docker's
# stop signal: the compose file drops the capability to signal another user's processes.
BIN="/sbin/tini -- /usr/local/bin/mcp-auth-proxy -- /usr/local/bin/icloud-mcp"

# Users picked from the data folder may not exist in /etc/passwd.
export HOME=/tmp

if [ "$(id -u)" != "0" ]; then
  # Already non-root (for example `user:` in compose).
  # shellcheck disable=SC2086
  exec $BIN
fi

if [ -n "${PUID:-}" ]; then
  RUN_UID="$PUID"
  RUN_GID="${PGID:-$PUID}"
  how="PUID/PGID"
elif [ "$(stat -c %u "$DATA_DIR")" != "0" ]; then
  RUN_UID="$(stat -c %u "$DATA_DIR")"
  RUN_GID="$(stat -c %g "$DATA_DIR")"
  how="owner of $DATA_DIR"
else
  chown "$APP_UID:$APP_GID" "$DATA_DIR"
  RUN_UID="$APP_UID"
  RUN_GID="$APP_GID"
  how="built-in app user"
fi

if [ "$RUN_UID" = "0" ]; then
  echo "ERROR: refusing to run as root. Set PUID/PGID in .env to your NAS user and group, or make a non-root user own $DATA_DIR." >&2
  exit 1
fi

# shellcheck disable=SC2016 # $1 is expanded by the inner shell
if ! su-exec "$RUN_UID:$RUN_GID" sh -c 'f="$1/.write-test"; : > "$f" && rm -f "$f"' _ "$DATA_DIR" 2>/dev/null; then
  cat >&2 <<EOF
ERROR: uid $RUN_UID (gid $RUN_GID, from $how) can't write to $DATA_DIR.
On Synology, folder ACLs decide who can write, not Linux ownership. An account
that writes only through a group (for example administrators) loses that group
here, because the container runs with just one group.
Fix one of these, then restart:
  - Set PUID and PGID in .env to a user and a group that the folder's ACL allows
    to write. Run 'id <user>' over SSH for the numbers. A non-admin user plus a
    group with its own Read & Write entry is the safest choice.
  - Or give the account that owns the folder its own Read & Write entry on it
    (File Station > Properties > Permission > Create).
  - Not on Synology? Recreate the folder as a user that can write to it.
EOF
  exit 1
fi

echo "Running as uid $RUN_UID, gid $RUN_GID ($how)"
# shellcheck disable=SC2086
exec su-exec "$RUN_UID:$RUN_GID" $BIN
