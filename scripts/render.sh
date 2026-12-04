#!/usr/bin/env bash
# Emit exactly one kind of input; ATE objects are not Kubernetes manifests.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
set -a
source "$root/release.env"
set +a
dir=$root/deployments/minimal
case ${1:-} in
  workers) envsubst '${WORKER_IMAGE}' < "$dir/workers.yaml.tmpl" ;;
  template) envsubst '${ACTOR_IMAGE}' < "$dir/actor-template.yaml" ;;
  n8n) envsubst '${N8N_IMAGE}' < "$dir/n8n.yaml.tmpl" ;;
  *) echo 'Usage: bash scripts/render.sh workers|template|n8n' >&2; exit 2 ;;
esac
