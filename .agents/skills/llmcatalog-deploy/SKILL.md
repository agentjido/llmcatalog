---
name: llmcatalog-deploy
description: "Decide whether a specific llmcatalog.dev release on Fly.io can proceed, should hold, or should be rolled back, using read-only evidence. Use for stage or production release, promotion, deploy verification and recovery questions. Plans only; it never deploys."
---

# llmcatalog deploy decisions

This skill returns **go, hold or recommend rollback** for one candidate SHA. It is a
read-only plan. Follow the [deployment and recovery plan](../../../DEPLOYMENT.md).
Report missing evidence and leave remote actions to the authorized operator.

Do not use it to choose or adopt LLMDB data. "Is Gemini Helium in the next `llm_db`
release?" belongs to [llmcatalog-data-update](../llmcatalog-data-update/SKILL.md).

## Facts this decision depends on

- [Deploy Fly PROD](../../../.github/workflows/fly-prod.yml) runs only on manual
  dispatch (rolling, `build/llmdb-prod.toml`). **A merge to main does not deploy. The
  dispatch is the production deployment.** It deploys the head of the dispatched ref
  when the run starts and does not check CI.
- [Deploy Fly STAGE](../../../.github/workflows/fly-stage.yml) runs only on manual
  dispatch (blue-green, `build/llmdb-stage.toml`).
- Each workflow builds its own image remotely from the [Dockerfile](../../../Dockerfile).
  Stage and production images for the same SHA are different builds; compare their IDs.
- [CI](../../../.github/workflows/ci.yml) success says nothing about the image build or
  the release serving traffic.
- [`/status`](../../../lib/petal_boilerplate_web/plugs/heartbeat_plug.ex) always returns
  `ok`. `/status/<hash>` reads `priv/hash`, which the build does not write, and the
  workflows pass no `COMMIT` build argument. The site cannot prove its own revision.
- The exact API returns the catalog snapshot ID:
  `GET /api/v1/models/{provider}/{model_id}`. A healthy process can serve stale data.

## Procedure

1. **Collect evidence.** Record the candidate SHA and CI run, then the image build
   and deploy run for each target. Use section 2 of the plan for the running release,
   image digest and `GH_SHA` label. Record the locked `llm_db` version, snapshot ID,
   history checkpoint and last verified rollback release. Mark missing evidence.
   Never ask for or print tokens.
2. **Local evidence.** Run `.agents/verify` on the candidate SHA, then
   `.agents/summarize --json <run-dir>`. Require `status: passed`, `freshness: current`
   and `data.source: hex`. Use `data.catalog.snapshot_id` as the expected snapshot. A
   `checkout` run is not release evidence. If the scripts are unavailable, use the CI
   steps as local evidence. See [AGENTS.md](../../../AGENTS.md#agent-scripts).
3. **Separate the phases.** Plan, preflight, stage, verify, promote and rollback. Before
   each remote change, name the target app, the workflow, the SHA and the owner who must
   approve it. Check for a queued or running deploy first to avoid duplicate dispatch.
4. **Verify the running release.** Match the running image to the reviewed SHA's build.
   Then check, read-only: `/status`; a LiveView browse path (`/`); an exact model and a
   miss; history (`/history`); `POST /api/mcp`; canonical redirects from
   [the runbook](../../../llmcatalog_runbook.md); stage `robots.txt` blocks indexing.
5. **Decide.** Go only with a matching revision, matching snapshot and passing checks.
   Hold when any revision evidence is missing. Recommend rollback only when a bad release
   is serving traffic; name the last verified release. Executing recovery needs explicit
   owner authorization.

## Stop conditions

| Situation | Step that stops | Result |
| --- | --- | --- |
| Image never built (deploy run failed before release) | 4 | Hold. Check the running image before recommending recovery. |
| Promotion SHA differs from the staged SHA | 3 | Hold. Stage the new SHA or promote the staged one. |
| `/status` ok but exact API snapshot differs from expected | 4 | Hold, or rollback if users get wrong data. |
| Stage and prod image IDs differ for one SHA | 4 | Expected; verify prod on its own. |
| No independent running revision | 1 | Hold and ask the owner for Fly release evidence. |

Confirm recovery with the same step 4 checks against the rollback release.

## Example

Prompt: "Can prod go out for `1fa3666`? CI is green."

Decision: CI run passed. [Deploy Fly PROD run 50410291069](https://github.com/agentjido/llmcatalog/actions/runs/50410291069)
failed while building the image: `mix deps.get` could not fetch a git dependency. No
image was built by that run. Check the Fly image label to identify the live SHA.

Result:

```text
Decision: HOLD (image never built; not a bad release)
Candidate: 1fa3666  CI: passed  Image: build failed  Release: none
Running revision unknown until the owner confirms the Fly image and GH_SHA
Local report unavailable for that historical build
Next step is to check the current main commit before the owner considers one retry.
```
