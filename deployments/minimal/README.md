# Minimal turn-lifecycle POC

This downstream deployment uses one main, regular execution, an isolated SQLite volume and the existing demo Atespace. The ActorTemplate has no command or args overrides. Its image entrypoint starts the daemon. A durable volume covers the workspace, but not the SDK under `/home/user/node_modules`.

| Component | Tested revision or image |
| --- | --- |
| n8n source | `feat/substrate-sandbox-minimal` worktree, based on upstream `30ea1b4614`, version 3.5.0 |
| n8n image | `substrate/n8n-minimal@sha256:0f261129fe0a90c3814d3c11756ab13a35c75063f2c925a89df979ef6838e7f7` (demo Harbor) |
| Actor image | `substrate/agent-runtime@sha256:3d65f224409b69f5935e1054c84e3e2dcb147fc3538118d7b38c921affc0cef9` (demo Harbor), SDK 1.5.0 |

Render `actor-template.yaml` with the full `ACTOR_IMAGE` digest reference. Create the template using `kubectl ate --preview create actor-template`. Wait for its golden tag. Render `n8n.yaml.tmpl` with `N8N_IMAGE`, `DEMO_HOST` and `DEMO_PORT`. Use `kubectl create --dry-run=server` before creating the resources. The manifest is for the private demo ingress, not a public production deployment.

## Verification on 2026-12-03 (UTC)

The provider probe ran in the new n8n pod against a dedicated Actor. The SDK resolved from the image with the workspace volume mounted. Public HTTP and HTTPS returned 200. At 17:00:50.736 the probe released the turn. At 17:05:50.843 atelet logged a volumes checkpoint. At 17:06:05.855 the Actor restored and the next turn read the workspace marker. At 17:11:05.962 the second volumes checkpoint completed. The Actor finished suspended. No Actor deletion was needed.

This probe and the text-only turn wiring tests do not use an LLM credential. For the editor acceptance test, complete owner setup and configure a model on this instance. Start a new Assistant thread and a custom Agent preview separately. Send a text-only turn on each, observe Actor creation before any tool call, then send another message inside the grace interval and verify the deadline moves. For custom Agents the scope can span multiple conversations; check suspension only after the last turn ends. Do not copy model credentials from another installation.
