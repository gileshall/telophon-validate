#!/usr/bin/env bash
# Build the image(s) under docker/ for linux/amd64, push them to Artifact
# Registry, and point the workflow's default images at what was pushed.
#
#   docker/publish.sh             build, push, update the defaults in wdl/*.wdl
#   docker/publish.sh --no-push   build only
#
# docker/<name>.Dockerfile builds the image "<name>", tagged with the short
# commit, with "-dirty" appended when docker/ or tools/ has uncommitted changes.
#
# Override with environment variables:
#   PROJECT   (default: gcloud's current project)
#   LOCATION  (default: us-central1)
#   REPO      (default: telophon)
set -euo pipefail

push=true
for arg in "$@"; do
  case "$arg" in
    --no-push) push=false ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

cd "$(dirname "$0")/.."

PROJECT="${PROJECT:-$(gcloud config get-value project 2>/dev/null)}"
LOCATION="${LOCATION:-us-central1}"
REPO="${REPO:-telophon}"
[ -n "$PROJECT" ] || { echo "no project: set PROJECT or run gcloud config set project" >&2; exit 1; }

host="${LOCATION}-docker.pkg.dev"
prefix="${host}/${PROJECT}/${REPO}"

tag="$(git rev-parse --short HEAD)"
if [ -n "$(git status --porcelain -- docker tools)" ]; then
  tag="${tag}-dirty"
fi

# Use a private docker config holding only the gcloud credential helper, so
# the push does not depend on whatever credential store ~/.docker names.
# The daemon address is taken from the current context first, since a fresh
# config directory has no contexts.
export DOCKER_HOST="${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}')}"
DOCKER_CONFIG="$(mktemp -d)"
export DOCKER_CONFIG
trap 'rm -rf "$DOCKER_CONFIG"' EXIT
plugins="$(brew --prefix 2>/dev/null || echo /usr/local)/lib/docker/cli-plugins"
printf '{"credHelpers":{"%s":"gcloud"},"cliPluginsExtraDirs":["%s"]}\n' \
  "$host" "$plugins" > "$DOCKER_CONFIG/config.json"

# Cross-building for amd64 needs BuildKit; the legacy builder cannot do it.
docker buildx version >/dev/null 2>&1 || {
  echo "docker buildx is not installed: brew install docker-buildx" >&2; exit 1; }

for dockerfile in docker/*.Dockerfile; do
  [ -f "$dockerfile" ] || continue
  name="$(basename "$dockerfile" .Dockerfile)"
  ref="${prefix}/${name}:${tag}"

  echo "building ${ref}"
  if $push; then output=--push; else output=--load; fi
  docker buildx build --platform linux/amd64 "$output" -f "$dockerfile" -t "$ref" .

  if $push; then
    # Set the first "String <name>_docker" in each workflow that has one.
    for wdl in wdl/*.wdl; do
      grep -q "^ *String ${name}_docker" "$wdl" || continue
      awk -v name="$name" -v ref="$ref" '
        !done && $0 ~ "^ *String " name "_docker( = \".*\")?$" {
          sub(/String .*/, "String " name "_docker = \"" ref "\""); done = 1
        }
        { print }' "$wdl" > "$wdl.tmp"
      mv "$wdl.tmp" "$wdl"
      echo "${wdl} ${name}_docker default set to ${ref}"
    done
  fi
  echo "done: ${ref}"
done
