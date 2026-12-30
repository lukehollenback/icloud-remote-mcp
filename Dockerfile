# icloud-remote-mcp
#
# Puts icloud-mcp (iCloud Calendar, Contacts and Mail over CalDAV, CardDAV, IMAP
# and SMTP) behind mcp-auth-proxy (an OAuth 2.1 sign-in gate that also turns a
# stdio MCP server into a streamable HTTP one). Both are MIT-licensed, so they are
# built from source and bundled. Their license files are in /usr/share/licenses.
#
# Supply chain: base images are pinned by digest, and each upstream is pinned to
# a tag AND the commit that tag pointed to when it was reviewed. If a tag is ever
# moved, the build fails instead of silently building different code. Go module
# downloads are checked against each project's go.sum.
#
# To upgrade: run scripts/upgrade.sh (see "Upgrading What's in the Image" in the
# README). It updates each *_VERSION/*_COMMIT pair and the base image digests.

ARG ICLOUD_MCP_VERSION=v1.15.1
ARG ICLOUD_MCP_COMMIT=d6ad8d25b072ac533b907c5121bffac536027509
ARG PROXY_VERSION=v2.11.5
ARG PROXY_COMMIT=54220d9811390a37f65104d2372a228cdb7b3fe2

FROM --platform=$BUILDPLATFORM golang:1.27.5-trixie@sha256:9e90ede802d84ae4c908cea5ebd9751386bd5c925d94e51c45b38844341e4e50 AS build

ARG ICLOUD_MCP_VERSION
ARG ICLOUD_MCP_COMMIT
ARG PROXY_VERSION
ARG PROXY_COMMIT
ARG TARGETOS
ARG TARGETARCH

ENV CGO_ENABLED=0 \
    GOTOOLCHAIN=local \
    GOFLAGS=-mod=readonly

WORKDIR /src

RUN set -eu; \
    fetch() { \
      git clone -q --depth 1 --branch "$2" "https://github.com/$1.git" "$4"; \
      actual="$(git -C "$4" rev-parse HEAD)"; \
      if [ "$actual" != "$3" ]; then \
        echo "ERROR: $1 tag $2 is at $actual, expected $3" >&2; exit 1; \
      fi; \
    }; \
    fetch ThomasCrouzet/icloud-mcp "$ICLOUD_MCP_VERSION" "$ICLOUD_MCP_COMMIT" icloud-mcp; \
    fetch sigbit/mcp-auth-proxy "$PROXY_VERSION" "$PROXY_COMMIT" mcp-auth-proxy

RUN cd icloud-mcp \
 && GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath -buildvcs=false \
      -ldflags="-s -w -X main.version=$ICLOUD_MCP_VERSION" \
      -o /out/bin/icloud-mcp ./cmd/icloud-mcp

RUN cd mcp-auth-proxy \
 && GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath -buildvcs=false \
      -ldflags="-s -w" -o /out/bin/mcp-auth-proxy .

RUN mkdir -p /out/licenses/icloud-mcp /out/licenses/mcp-auth-proxy \
 && cp icloud-mcp/LICENSE icloud-mcp/THIRD_PARTY_NOTICES.md /out/licenses/icloud-mcp/ \
 && cp mcp-auth-proxy/LICENSE /out/licenses/mcp-auth-proxy/

FROM alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e

ARG ICLOUD_MCP_VERSION
ARG PROXY_VERSION

LABEL org.opencontainers.image.title="icloud-remote-mcp" \
      org.opencontainers.image.description="iCloud Calendar, Contacts and Mail as a remote MCP server with OAuth sign-in, for Claude custom connectors" \
      org.opencontainers.image.source="https://github.com/lukehollenback/icloud-remote-mcp" \
      org.opencontainers.image.licenses="MIT" \
      io.github.lukehollenback.icloud-mcp.version="$ICLOUD_MCP_VERSION" \
      io.github.lukehollenback.mcp-auth-proxy.version="$PROXY_VERSION"

# tini: PID 1 that forwards signals and reaps children, started by entrypoint.sh.
# su-exec: drops from root to the data folder's owner, PUID/PGID, or the app user
# (see entrypoint.sh).
RUN apk add --no-cache ca-certificates tzdata tini su-exec \
 && addgroup -S -g 10001 app \
 && adduser -S -D -H -u 10001 -G app -s /sbin/nologin app \
 && mkdir /data && chown app:app /data && chmod 700 /data

COPY --from=build /out/bin/ /usr/local/bin/
COPY --from=build /out/licenses/ /usr/share/licenses/
COPY --chmod=755 entrypoint.sh /usr/local/bin/entrypoint.sh

# Runtime defaults. Everything here can be overridden in .env.
ENV LISTEN=:8080 \
    NO_AUTO_TLS=true \
    DATA_PATH=/data \
    ICLOUD_MCP_READ_ONLY=true \
    ICLOUD_MCP_CONFIRM_EFFECTS=off

VOLUME ["/data"]
EXPOSE 8080

# Healthy once the auth proxy answers OAuth discovery. If icloud-mcp exits (for
# example on a bad setting), the proxy exits too and Docker restarts the container.
HEALTHCHECK --interval=60s --timeout=10s --start-period=60s --retries=3 \
  CMD wget -q -O /dev/null "http://127.0.0.1${LISTEN}/.well-known/oauth-authorization-server" || exit 1

# mcp-auth-proxy shuts down cleanly on SIGINT only.
STOPSIGNAL SIGINT

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
