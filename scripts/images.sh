#!/usr/bin/env bash
# Read-only GHCR checks. The two publisher branches build and push the images.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/release.env"
n8n=${N8N_IMAGE%@*}:minimal-${N8N_REV:0:10}
actor=${ACTOR_IMAGE%@*}:minimal-${ACTOR_REV:0:10}
fail() { echo "$*" >&2; exit 1; }
verify() (
  # Verify anonymous access too: Kubernetes and atelet have separate pull paths.
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT; export DOCKER_CONFIG=$tmp
  for image in "$N8N_IMAGE" "$ACTOR_IMAGE" "$WORKER_IMAGE"; do
    [[ $(crane digest "$image") == "${image##*@}" ]] || fail "Digest mismatch: $image"
    crane validate --fast --remote "$image"
    cfg=$(crane config --platform linux/amd64 "$image")
    jq -e '.os=="linux" and .architecture=="amd64"' <<< "$cfg" >/dev/null
    if [[ $image != "$WORKER_IMAGE" ]]; then
      rev=$N8N_REV; [[ $image != "$ACTOR_IMAGE" ]] || rev=$ACTOR_REV
      jq -e --arg rev "$rev" '.config.Labels["org.opencontainers.image.revision"]==$rev' <<< "$cfg" >/dev/null
    fi
    echo "Verified $image"
  done
)
case ${1:-} in
  refs)
    for tag in "$n8n" "$actor"; do
      digest=$(crane digest "$tag")
      echo "${tag%:*}@$digest"
    done
    ;;
  verify) verify ;;
  *) fail 'Usage: bash scripts/images.sh verify|refs' ;;
esac
