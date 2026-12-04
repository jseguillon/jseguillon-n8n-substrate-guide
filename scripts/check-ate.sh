#!/usr/bin/env bash
# Read-only. Run after creating the API objects, before starting n8n.
set -euo pipefail
: "${KUBECTL_CONTEXT:?Set KUBECTL_CONTEXT to the intended cluster}"
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/release.env"
k=(kubectl --context "$KUBECTL_CONTEXT")
a=(kubectl ate --context "$KUBECTL_CONTEXT" --preview)
export ATE_CLIENT_SERVICE_ACCOUNT=${ATE_CLIENT_SERVICE_ACCOUNT:-ate-operator}
"${k[@]}" get ns n8n-app -o json | jq -e '.metadata.labels["ate.dev/api-access"]=="true"' >/dev/null
"${k[@]}" get sa n8n -n n8n-app -o name
"${k[@]}" -n n8n-sandboxes get workerpool n8n-sandbox -o json | jq -e --arg image "$WORKER_IMAGE" '
 .spec.workerImage==$image and .metadata.labels.workload=="n8n-sandbox" and
 any(.spec.sandboxClasses[];.name=="gvisor") and .status.readyReplicas>=1' >/dev/null
"${a[@]}" get workers -n n8n-sandboxes -l workload=n8n-sandbox --sandbox-class gvisor -o json | jq -e '
 any(.workers[]?; .status.state=="WORKER_STATE_ACTIVE")' >/dev/null
"${a[@]}" get access-policy -a n8n-sandboxes -o json | jq -e '
 any(.bindings[]?;.role=="editor" and (.members|index("user:system:serviceaccount:n8n-app:n8n")!=null))' >/dev/null
expected=$(bash "$root/scripts/render.sh" template | python3 -c 'import json,sys,yaml; print(json.dumps(yaml.safe_load(sys.stdin)))')
"${a[@]}" get actor-template n8n-minimal-sdk-v1 -a n8n-sandboxes -o json | jq -e --argjson e "$expected" '
 .containers==$e.containers and .resources==$e.resources and .volumes==$e.volumes and
 .snapshotConfig==$e.snapshotConfig and .workerSelector==$e.workerSelector and
 (.status.goldenSnapshotStatus.goldenTag.name // "")!=""' >/dev/null || {
 echo 'Template missing, not golden-ready, or different from the pinned template. Inspect it; do not delete a template in use.' >&2; exit 1; }
echo 'Worker registration, app identity, Atespace access and pinned golden template checked.'
