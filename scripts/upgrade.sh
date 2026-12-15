#!/usr/bin/env bash
# Finds the newest versions of everything this image is built from and, with
# --apply, writes them into the Dockerfile and docker-compose.yml.
#
#   scripts/upgrade.sh           # report only
#   scripts/upgrade.sh --apply   # update the files, then review `git diff`
#
# Covers: icloud-mcp and mcp-auth-proxy (tag + commit), the Go toolchain and
# Alpine base images (tag + digest), and cloudflared (compose tag).
# Needs: git, curl, perl. Docker with buildx is needed for image digests; without
# it, digests are skipped and reported.
#
# Works with the macOS system bash (3.2) and BSD tools.
set -euo pipefail

cd "$(dirname "$0")/.."

APPLY=false
[ "${1:-}" = "--apply" ] && APPLY=true

DOCKERFILE=Dockerfile
COMPOSE=docker-compose.yml
CHANGES=0
WARNINGS=0

say()  { printf '%s\n' "$*"; }
warn() { printf 'WARN  %s\n' "$*" >&2; WARNINGS=$((WARNINGS + 1)); }

# Replace text in a file with a Perl regex. Keeps this portable across GNU and BSD.
replace() { # file regex replacement
  FROM="$2" TO="$3" perl -pi -e 's/$ENV{FROM}/$ENV{TO}/g' "$1"
}

arg_value() { # ARG name -> value from the Dockerfile
  sed -n "s/^ARG $1=//p" "$DOCKERFILE" | head -1
}

latest_tag() { # repo url, extended regex for stable tags
  git ls-remote --tags --refs --sort=-v:refname "$1" 2>/dev/null \
    | awk '{print $2}' | sed 's#^refs/tags/##' | grep -E "$2" | head -1
}

tag_commit() { # repo url, tag -> commit the tag points to
  local c
  c="$(git ls-remote "$1" "refs/tags/$2^{}" | cut -f1)"
  [ -n "$c" ] || c="$(git ls-remote "$1" "refs/tags/$2" | cut -f1)"
  printf '%s' "$c"
}

image_digest() { # image:tag -> sha256:... of its multi-platform index
  if ! docker buildx version >/dev/null 2>&1; then
    return 1
  fi
  docker buildx imagetools inspect "$1" 2>/dev/null | awk '/^Digest:/ {print $2; exit}'
}

upgrade_tool() { # label, github owner/repo, ARG prefix
  local label="$1" repo="$2" prefix="$3" url cur_tag cur_commit new_tag new_commit
  url="https://github.com/$repo"
  cur_tag="$(arg_value "${prefix}_VERSION")"
  cur_commit="$(arg_value "${prefix}_COMMIT")"
  new_tag="$(latest_tag "$url" '^v[0-9]+\.[0-9]+\.[0-9]+$')"
  if [ -z "$new_tag" ]; then warn "$label: could not list tags from $url"; return; fi
  new_commit="$(tag_commit "$url" "$new_tag")"

  if [ "$new_tag" = "$cur_tag" ] && [ "$new_commit" = "$cur_commit" ]; then
    say "OK    $label $cur_tag is the latest"
    return
  fi
  if [ "$new_tag" = "$cur_tag" ]; then
    warn "$label: tag $cur_tag now points to $new_commit, not $cur_commit. Someone moved the tag; find out why before trusting it."
    return
  fi
  say "NEW   $label $cur_tag -> $new_tag"
  say "      Review: $url/compare/$cur_tag...$new_tag"
  say "      Release notes: $url/releases/tag/$new_tag"
  CHANGES=$((CHANGES + 1))
  if $APPLY; then
    replace "$DOCKERFILE" "^ARG ${prefix}_VERSION=.*" "ARG ${prefix}_VERSION=$new_tag"
    replace "$DOCKERFILE" "^ARG ${prefix}_COMMIT=.*" "ARG ${prefix}_COMMIT=$new_commit"
  fi
}

upgrade_base_image() { # label, image name, new tag
  local label="$1" name="$2" new_tag="$3" cur cur_tag cur_digest new_digest
  cur="$(grep -Eo "$name:[^@ ]+@sha256:[0-9a-f]+" "$DOCKERFILE" | head -1)"
  cur_tag="${cur%%@*}"; cur_tag="${cur_tag#*:}"
  cur_digest="${cur#*@}"

  if ! new_digest="$(image_digest "$name:$new_tag")" || [ -z "$new_digest" ]; then
    warn "$label: can't look up the digest for $name:$new_tag (Docker with buildx needed). Current: $name:$cur_tag"
    return
  fi
  if [ "$new_tag" = "$cur_tag" ] && [ "$new_digest" = "$cur_digest" ]; then
    say "OK    $label $name:$cur_tag is current"
    return
  fi
  if [ "$new_tag" = "$cur_tag" ]; then
    say "NEW   $label $name:$cur_tag was rebuilt (security and package updates)"
  else
    say "NEW   $label $name:$cur_tag -> $name:$new_tag"
  fi
  CHANGES=$((CHANGES + 1))
  if $APPLY; then
    replace "$DOCKERFILE" "$name:[^@ ]+@sha256:[0-9a-f]+" "$name:$new_tag@$new_digest"
  fi
}

say "Checking for upgrades..."
say

# 1. The bundled tools
upgrade_tool "icloud-mcp" "ThomasCrouzet/icloud-mcp" "ICLOUD_MCP"
upgrade_tool "mcp-auth-proxy" "sigbit/mcp-auth-proxy" "PROXY"

# 2. Go toolchain (build stage). Keep the current Debian suffix, e.g. -trixie.
cur_go="$(grep -Eo 'golang:[^@ ]+' "$DOCKERFILE" | head -1)"
go_suffix="$(printf '%s' "${cur_go#golang:}" | sed -E 's/^[0-9.]+//')"
if new_go="$(curl -fsS 'https://go.dev/VERSION?m=text' 2>/dev/null | head -1 | sed 's/^go//')" && [ -n "$new_go" ]; then
  upgrade_base_image "Go" golang "$new_go$go_suffix"
else
  warn "Go: could not reach go.dev to find the latest release"
fi

# 3. Alpine (runtime stage), by latest stable release
if alpine="$(curl -fsS https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/x86_64/latest-releases.yaml 2>/dev/null \
      | awk '/version:/ {print $2; exit}')" && [ -n "$alpine" ]; then
  upgrade_base_image "Alpine" alpine "$(printf '%s' "$alpine" | cut -d. -f1,2)"
else
  warn "Alpine: could not reach dl-cdn.alpinelinux.org to find the latest release"
fi

# 4. cloudflared (compose file)
cur_cf="$(grep -Eo 'cloudflare/cloudflared:[^ ]+' "$COMPOSE" | head -1)"
cur_cf="${cur_cf#*:}"
new_cf="$(latest_tag https://github.com/cloudflare/cloudflared '^[0-9]{4}\.[0-9]+\.[0-9]+$')"
if [ -z "$new_cf" ]; then
  warn "cloudflared: could not list tags"
elif [ "$new_cf" = "$cur_cf" ]; then
  say "OK    cloudflared $cur_cf is the latest"
else
  say "NEW   cloudflared $cur_cf -> $new_cf"
  CHANGES=$((CHANGES + 1))
  if $APPLY; then
    replace "$COMPOSE" 'cloudflare/cloudflared:[^\s]+' "cloudflare/cloudflared:$new_cf"
  fi
fi

say
if [ "$CHANGES" -eq 0 ]; then
  say "Everything is up to date."
elif $APPLY; then
  say "Updated $CHANGES item(s). Next: review \`git diff\` and the upstream changes linked above,"
  say "then open a pull request so CI builds and tests the image."
else
  say "$CHANGES upgrade(s) available. Run again with --apply to write them."
fi
[ "$WARNINGS" -eq 0 ] || say "$WARNINGS warning(s) above."
