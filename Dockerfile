# icloud-remote-mcp
#
# Puts icloud-mcp (iCloud Calendar, Contacts and Mail over CalDAV, CardDAV, IMAP
# and SMTP) behind mcp-auth-proxy (an OAuth 2.1 sign-in gate that also turns a
# stdio MCP server into a streamable HTTP one). Both are MIT-licensed, so they are
# built from source at the pinned tags below and bundled in the image. Their
# license files are copied to /usr/share/licenses.
#
# Bump the versions to upgrade, then tag a new release of this repo.

ARG ICLOUD_MCP_VERSION=v1.12.2
ARG AUTH_PROXY_VERSION=v2.11.1

FROM --platform=$BUILDPLATFORM golang:1.27-bookworm AS build

ARG ICLOUD_MCP_VERSION
ARG AUTH_PROXY_VERSION
ARG TARGETOS
ARG TARGETARCH

ENV CGO_ENABLED=0 \
    GOTOOLCHAIN=auto

WORKDIR /src

RUN git clone -q --depth 1 --branch "$ICLOUD_MCP_VERSION" \
      https://github.com/ThomasCrouzet/icloud-mcp.git icloud-mcp \
 && git clone -q --depth 1 --branch "$AUTH_PROXY_VERSION" \
      https://github.com/sigbit/mcp-auth-proxy.git mcp-auth-proxy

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

FROM alpine:3.22

ARG ICLOUD_MCP_VERSION
ARG AUTH_PROXY_VERSION

LABEL org.opencontainers.image.title="icloud-remote-mcp" \
      org.opencontainers.image.description="iCloud Calendar, Contacts and Mail as a remote MCP server with OAuth sign-in, for Claude custom connectors" \
      org.opencontainers.image.source="https://github.com/lukehollenback/icloud-remote-mcp" \
      org.opencontainers.image.licenses="MIT"

RUN apk add --no-cache ca-certificates tzdata tini

COPY --from=build /out/bin/ /usr/local/bin/
COPY --from=build /out/licenses/ /usr/share/licenses/

# Runtime defaults. Everything here can be overridden in .env.
ENV BUNDLED_ICLOUD_MCP=$ICLOUD_MCP_VERSION \
    BUNDLED_AUTH_PROXY=$AUTH_PROXY_VERSION \
    LISTEN=:8080 \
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

ENTRYPOINT ["/sbin/tini", "--", "/usr/local/bin/mcp-auth-proxy", "--", "/usr/local/bin/icloud-mcp"]
