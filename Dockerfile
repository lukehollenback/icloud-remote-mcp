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
# To upgrade a tool: bump its *_VERSION and *_COMMIT together
# (git ls-remote https://github.com/<owner>/<repo> 'refs/tags/<tag>^{}'),
# review the upstream diff, then tag a new release of this repo.

ARG ICLOUD_MCP_VERSION=v1.12.2
ARG ICLOUD_MCP_COMMIT=144d4ce1a7c32fe613ea9e1e86ccc15b95716279
ARG AUTH_PROXY_VERSION=v2.11.1
ARG AUTH_PROXY_COMMIT=6d6eea83493f251f946d3d6ef86c63a676d90244

FROM --platform=$BUILDPLATFORM golang:1.27.5-trixie@sha256:0927a69e8e51ee2a7c8a9eebd81faf0dc9b363f3192a7e84f8c9b41635565f3c AS build

ARG ICLOUD_MCP_VERSION
ARG ICLOUD_MCP_COMMIT
ARG AUTH_PROXY_VERSION
ARG AUTH_PROXY_COMMIT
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
    fetch sigbit/mcp-auth-proxy "$AUTH_PROXY_VERSION" "$AUTH_PROXY_COMMIT" mcp-auth-proxy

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

FROM alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc

ARG ICLOUD_MCP_VERSION
ARG AUTH_PROXY_VERSION

LABEL org.opencontainers.image.title="icloud-remote-mcp" \
      org.opencontainers.image.description="iCloud Calendar, Contacts and Mail as a remote MCP server with OAuth sign-in, for Claude custom connectors" \
      org.opencontainers.image.source="https://github.com/lukehollenback/icloud-remote-mcp" \
      org.opencontainers.image.licenses="MIT" \
      io.github.lukehollenback.icloud-mcp.version="$ICLOUD_MCP_VERSION" \
      io.github.lukehollenback.mcp-auth-proxy.version="$AUTH_PROXY_VERSION"

# tini: PID 1 that forwards signals and reaps children.
# su-exec: drops from root to the app user after fixing /data ownership.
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

ENTRYPOINT ["/sbin/tini", "--", "/usr/local/bin/entrypoint.sh"]
