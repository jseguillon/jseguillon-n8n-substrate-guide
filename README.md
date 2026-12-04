# Deploy the minimal n8n Substrate PR

Run the [pinned n8n change](https://github.com/jseguillon/n8n/compare/30ea1b4614b46be132f6c6768fe0db0a4a4f0d21...f85a9ba2abe635f06412a7b19d314a2da8fbdf65) on **one Kubernetes cluster**: one regular-mode n8n main, two gVisor workers and a durable workspace per Actor. The walkthrough uses a ClusterIP service and a localhost port-forward. No image build, ingress, Helm chart or model key is needed to install n8n. A configured model is needed for the chat acceptance test.

| Component | Pinned version | Used for |
|---|---|---|
| n8n | **3.5.0**, `jseguillon/n8n` at `f85a9ba2ab` (base `30ea1b4614`) | Assistant and custom Agent Substrate provider; `linux/amd64` |
| Actor daemon | `jseguillon/n8n-sandbox-service-substrate` at `c435c3bd57` | UID 1000, Node 24.21.0, `@n8n/workflow-sdk` 1.5.0, tsx 4.19.3, TypeScript 7.0.2; `linux/amd64` |
| ATE control plane, CLI and gVisor worker | **v1.0.0**, `agent-substrate/substrate` at `b34fbee742` | Control API v1, router mTLS, volume snapshots |

[`release.env`](release.env) pins the full Git SHAs and public GHCR digests. The [n8n build](https://github.com/jseguillon/n8n/actions/runs/47350520518) and [Actor build](https://github.com/jseguillon/n8n-sandbox-service-substrate/actions/runs/47350518881) passed their smoke tests before publication. Use these pins for the minimal PR; the older n8n 2.48 profile-picker build implements a different provider.

## 1. Check the release and the target

From the checkout containing this README (guide branch `deploy/substrate-minimal`), use **Bash** for the commands below. The helper scripts resolve paths relative to the checkout; keep rendered manifests private to the install.

```bash
set -euo pipefail
export GUIDE_DIR="$PWD"
source "$GUIDE_DIR/release.env"
export KUBECTL_CONTEXT='<your-context>' ATE_CLIENT_SERVICE_ACCOUNT=ate-operator
k() { kubectl --context "$KUBECTL_CONTEXT" "$@"; }
a() { kubectl ate --context "$KUBECTL_CONTEXT" --preview "$@"; }
export OUT=$(mktemp -d)
bash scripts/images.sh verify            # anonymous GHCR access, platform and source revisions
for name in workers template n8n; do bash scripts/render.sh "$name" > "$OUT/$name.yaml"; done
k get nodes -L kubernetes.io/arch
k get storageclass
k api-resources --api-group=certificates.k8s.io
```

Install tools: `kubectl`, `kubectl-ate` **v1.0.0** (`kubectl ate --version`), Bash, `jq`, `envsubst`, Python 3 with PyYAML, and `crane` (tested with 0.22.1). For a fresh ATE install also provide Git and Go 1.27.3+. The cluster must support **PodCertificate and ClusterTrustBundle projections**, a default RWO StorageClass, privileged ATE/worker namespaces, and amd64 nodes. The WorkerPool requests 2 CPUs and 16 GiB in total. The bundled PostgreSQL requests 2 CPUs, 1 GiB and a **500 GiB** claim by default. Size it before creating the PVC. n8n gets a separate 2 GiB claim. Never reuse another instance's n8n data volume.

**Already running ATE v1.0.0?** Skip section 2. Confirm its snapshot backend, signer, operator access, gVisor SandboxConfig and router allowlist match the requirements below. Existing Kubernetes by itself does not mean ATE is installed.

## 2. Fresh clusters: install ATE and snapshot storage

Use the [v1.0.0 upstream installer](https://github.com/agent-substrate/substrate/blob/v1.0.0/docs/guides/operator-install.md). The following is the generic Kubernetes, **S3-compatible** route. Supply a private, already-created bucket/prefix reachable from ATE, a trusted TLS endpoint, and read/write/list/delete credentials for that prefix. No object-store credentials belong in the Actor. For GCS use the upstream GCS setup instead of the S3 patch/config/secret and supply the real project, transfer identity and `gs://` location.

```bash
git clone --branch v1.0.0 --depth 1 https://github.com/agent-substrate/substrate.git "$OUT/substrate"
git clone --branch feat/substrate-minimal-sdk-image https://github.com/jseguillon/n8n-sandbox-service-substrate.git "$OUT/daemon"
git -C "$OUT/daemon" checkout --detach "$ACTOR_REV"
test "$(git -C "$OUT/substrate" rev-parse HEAD)" = "$ATE_REV"
EX="$OUT/daemon/docs/examples"
git -C "$OUT/substrate" apply "$EX/substrate-v1.0.0-generic-k8s.patch"
git -C "$OUT/substrate" apply "$EX/substrate-v1.0.0-s3.patch" # S3 only
k create namespace ate-system
k label ns ate-system pod-security.kubernetes.io/enforce=privileged
k -n ate-system create sa ate-operator
export S3_REGION='<region>' S3_ENDPOINT='https://<object-storage-endpoint>'
envsubst '${S3_REGION} ${S3_ENDPOINT}' < "$EX/substrate-v1.0.0-s3-config.yaml.tmpl" | k create -f -
k -n ate-system create secret generic substrate-s3-credentials \
  --from-file=AWS_ACCESS_KEY_ID=/secure/path/access-key \
  --from-file=AWS_SECRET_ACCESS_KEY=/secure/path/secret-key
export SNAPSHOT_LOCATION='s3://<bucket>/<dedicated-prefix>/'
export GCP_PROJECT_ID=unused-for-s3 SNAPSHOT_TRANSFER_GSA_NAME=unused-for-s3
```

The generic patch removes GKE-only monitoring and registry mounts. The S3 patch connects both transfer components to the ConfigMap and Secret; v1.0.0 still needs the GCP placeholders for installer preflight. If reducing PostgreSQL capacity, edit `manifests/ate-install/postgres/postgres.yaml` in the patched checkout now. If the certificate controller already serves other applications, inspect shared signer pools and trust bundles before installation; never remove a shared signer to reinstall this guide.

```bash
(cd "$OUT/substrate"
 go install ./cmd/kubectl-ate
 go run ./cmd/ate-setup --context "$KUBECTL_CONTEXT" \
   --image-repo ghcr.io/agent-substrate/substrate --image-tag v1.0.0 \
   --rollout-timeout=5m --credential-provider='{"enabled":false}' --sandbox-classes=gvisor \
   --ateapi-authz-bootstrap-owners=system:serviceaccount:ate-system:ate-operator \
   --ingress-allowed-spiffe-ids=spiffe://cluster.local/ns/n8n-app/sa/n8n \
   --snapshot-location="$SNAPSHOT_LOCATION" --gcp-project-id="$GCP_PROJECT_ID" \
   --snapshot-transfer-gsa-name="$SNAPSHOT_TRANSFER_GSA_NAME" deploy ate-system)
export PATH="$(go env GOPATH)/bin:$PATH"
k -n ate-system rollout status deploy/ate-api-server
k -n ate-system rollout status ds/atelet
k get sandboxconfig gvisor-default
a get atespaces
```

If that last command reports **invalid bearer token** on a cluster with private Kubernetes OIDC discovery, inspect the issuer first. `python3 scripts/configure-kubernetes-jwt.py --context "$KUBECTL_CONTEXT"` configures the API's Kubernetes JWT provider to use its projected CA/token and restarts the API. Retry `a get atespaces`. Router mTLS is separate: its trusted SPIFFE allowlist must include `spiffe://cluster.local/ns/n8n-app/sa/n8n`. On an existing install preserve its other authorized callers. This identity can route to Actors, so dedicate the ServiceAccount to trusted n8n workloads.

## 3. Create workers, identity and template

Review `$OUT/*.yaml`. The table distinguishes the two APIs; don't feed an ActorTemplate to `kubectl apply`.

| Owner | Objects for this install |
|---|---|
| Kubernetes | `n8n-app` namespace with `ate.dev/api-access=true`, `n8n` ServiceAccount; privileged `n8n-sandboxes` namespace, `n8n-sandbox` WorkerPool (`gvisor`, label `workload=n8n-sandbox`); n8n PVC, Deployment, Service |
| ATE Control API | `n8n-sandboxes` Atespace, its `default` access policy granting the n8n principal `editor`, immutable `n8n-minimal-sdk-v1` ActorTemplate |
| n8n at runtime | Workspace Actor and its `default` egress policy before resume. No operator-created egress ConfigMap, golden egress rule or Actor is required. |

For **new names** run the following. On a shared installation, inspect each existing object first and skip its create only if compatible; never replace access bindings or delete an in-use template to resolve a name collision. If reusing the worker namespace, create only the missing WorkerPool document. If an immutable template differs, provision a distinct template name and update the n8n env and check script together for a **fresh** instance: existing Actors reference their original template.

```bash
k create -f "$GUIDE_DIR/deployments/minimal/identity.yaml"
k create -f "$OUT/workers.yaml"
k -n n8n-sandboxes wait workerpool/n8n-sandbox --for=jsonpath='{.status.readyReplicas}'=2 --timeout=10m
a get workers -n n8n-sandboxes -l workload=n8n-sandbox
a create atespace n8n-sandboxes
a create access-policy -a n8n-sandboxes -f "$GUIDE_DIR/deployments/minimal/access-policy.yaml"
a create actor-template -f "$OUT/template.yaml"
a get actor-template n8n-minimal-sdk-v1 -a n8n-sandboxes
```

Wait for an active worker and a **non-empty golden tag**, then run `bash scripts/check-ate.sh`. First image pulls into atelet's cache can take minutes. If the tag stays empty, inspect template status, worker registration/labels, atelet pull errors and snapshot storage. The template runs the daemon's image entrypoint, probes `/healthz` on port 80, drops all capabilities except `NET_BIND_SERVICE`, and snapshots **volumes only**. Mount `/home/user/workspace`, not `/home/user`: the SDK and TypeScript tools are baked into its parent. There is no runtime dependency bootstrap.

## 4. Start n8n

```bash
k create --dry-run=server -f "$OUT/n8n.yaml"  # fresh install; names must be free
k create -f "$OUT/n8n.yaml"
k -n n8n-app rollout status deploy/n8n-substrate-minimal --timeout=5m
k -n n8n-app port-forward svc/n8n-substrate-minimal 5678:5678
```

Open **http://localhost:5678** and complete owner setup. This manifest uses loopback HTTP; for an external URL configure TLS, secure cookies, the actual editor/webhook URLs and trusted proxy hops. The single replica uses `Recreate`, SQLite and `fsGroup: 1000`. Do not enable queue execution or multi-main.

The manifest enables the Assistant and Agent sandboxes and selects `N8N_INSTANCE_AI_SANDBOX_PROVIDER=substrate`. Startup and settings require **all eight** values: `SUBSTRATE_API_ENDPOINT`, `SUBSTRATE_SERVER_NAME`, `SUBSTRATE_ROUTER_URL` (HTTPS), `SUBSTRATE_ATESPACE`, `SUBSTRATE_ACTOR_TEMPLATE`, `SUBSTRATE_CA_FILE`, `SUBSTRATE_TOKEN_FILE` and `SUBSTRATE_ROUTER_CREDENTIAL_FILE`. The pod projects a rotating token with audience `api.ate-system.svc`, the service-DNS CA, and the router PodIdentity cert/key bundle. Don't copy them into n8n credentials or print them. A Ready pod alone doesn't prove the router accepts its identity.

## 5. Verify the actual workspace lifecycle

Configure a supported model in n8n. Record `a get actors -a n8n-sandboxes` before testing. Repeat these steps in an **Assistant thread** and a **custom Agent preview** with sandbox tools enabled:

1. Ask for a short reply without tools. Expect no new Actor or generation change.
2. Ask it to run `pwd` and write a unique marker file in `/home/user/workspace`. Expect a running Actor (new or resumed). Record its name and marker. Assistant threads and custom Agent scopes need not map one-to-one to chats.
3. Use `a get egress-policy <actor-name> -a n8n-sandboxes -o yaml`. With public access the policy allows HTTP/80 and TLS passthrough/all ports to all hosts. With a custom Agent's **Settings → Advanced → Sandbox internet access** off, expect no rules. A mode change selects a different workspace; n8n refuses to resume an Actor whose existing policy differs. `N8N_AGENTS_AI_SANDBOX_EGRESS_POLICY=opt-out` is the example default; `opt-in` and `disabled` are also supported. Knowledge workspaces stay offline.
4. Stop using tools. Five minutes after the last outstanding file/command operation finishes, n8n requests asynchronous suspension. Watch `a get actors -a n8n-sandboxes` until `SUSPENDED`. Text-only replies do **not** extend this interval. A failed request retries after 10 seconds, then another 30 seconds; fresh activity cancels pending retries.
5. In the **same scope and internet mode**, ask it to read the marker using a tool. Check its value and that the same Actor resumes. Remove only your marker. Only durable files survive; processes and memory do not. If the main exits or all three suspend requests fail, an Actor can remain running. The operator owns inventory, retention and deletion; there is no background reaper.

**Validation record (2026-12-04):** On Talos 1.14.0 / Kubernetes 1.37.0 amd64, n8n `f85a9ba2ab` ran by digest on the existing ATE v1.0.0 installation. Text-only turns in both UIs left inventory and generations unchanged. Both workspaces wrote distinct markers, reached `SUSPENDED`, resumed and returned their original contents. The running deployment used Harbor, including a prior build of the SDK Actor. The new Actor archive was tested locally with the workspace mounted: daemon health, UID and SDK/tool resolution passed. This is not a fresh-cluster or GHCR deployment result.

**Rollback/cleanup:** Record the previous image digest before an upgrade and back up the n8n PVC (including its encryption key). To revert a compatible image, set the Deployment's `n8n` container back to that digest and wait for rollout. A rollback does not revert database migrations. For a disposable install, stop n8n, inventory its Actors, and decide explicitly which to suspend or delete. Preserve PVCs, object storage, ATE identities, signers and templates still used elsewhere. Do not delete namespaces as a shortcut.

## Maintainers: build and publish the two GHCR images

GitHub Actions publishes the two images on the existing fork branches. The publisher commit and the **source commit** are different: each workflow checks out its pinned `SOURCE_REV`, labels the image with that revision, and pushes the smoke-tested `linux/amd64` image as `minimal-<first 10 characters of SOURCE_REV>`.

| Publisher branch and workflow | Build and smoke check |
|---|---|
| [`jseguillon/n8n:feat/substrate-ghcr-publish`](https://github.com/jseguillon/n8n/blob/feat/substrate-ghcr-publish/.github/workflows/build-substrate-n8n.yml) | `pnpm build:n8n` and Docker bake; tests the installed n8n version and sandbox export |
| [`jseguillon/n8n-sandbox-service-substrate:feat/substrate-sandbox-build`](https://github.com/jseguillon/n8n-sandbox-service-substrate/blob/feat/substrate-sandbox-build/.github/workflows/build-substrate-sandbox.yml) | `Dockerfile.substrate-sandbox`; tests daemon health, non-root UID and SDK/tool resolution with the workspace mounted |

For a new release, update `SOURCE_REV` and any version-specific smoke assertions **on the corresponding publisher branch**. Pushing a change to its workflow file triggers the build. No GHCR login on the workstation is needed. Wait for successful runs on both repos; match their source revisions to `N8N_REV` and `ACTOR_REV` in `release.env`. Then, from the guide checkout:

```bash
bash scripts/images.sh refs      # Resolve the source-qualified tags from GHCR.
# Copy these references to N8N_IMAGE and ACTOR_IMAGE in release.env.
bash scripts/images.sh verify    # Check public access, platform and source revision at the digests.
```

Distribute the verified lock alongside the guide. Deployed manifests use its digests even if a workflow later rebuilds the same tag.
