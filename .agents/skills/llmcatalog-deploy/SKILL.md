---
name: llmcatalog-deploy
description: "Decide whether a specific llmcatalog.dev release on Fly.io can proceed, should hold, or should be rolled back, using read-only evidence. Use for stage or production release, promotion, deploy verification and recovery questions. Plans only; it never deploys."
---

# llmcatalog deploy decisions

This skill returns **go, hold or recommend rollback** for one candidate SHA. It is a
read-only plan. Operational steps come from the
[deployment plan (#161)](https://github.com/agentjido/llmcatalog/issues/161); until that
runbook is reviewed, every remote step below is a proposal for the owner, not an action.

Do not use it to choose or adopt LLMDB data. "Is Gemini Helium in the next `llm_db`
release?" belongs to [llmcatalog-data-update](../llmcatalog-data-update/SKILL.md).

## Facts this decision depends on

- A push to `main` runs [Deploy Fly PROD](../../../.github/workflows/fly-prod.yml)
  (rolling, `build/llmdb-prod.toml`). **A merge to main is a production deployment.**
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

1. **Collect evidence.** Candidate SHA; CI run for it; image build and deploy run for each
   target; running release and image ID from Fly (`fly releases --image`, run by an owner
   with read access); locked `llm_db` version from `mix.lock`; expected snapshot ID and
   history checkpoint; last verified rollback release. Mark each item found or missing.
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
| Image never built (deploy run failed before release) | 4 | Hold. Old release still serves; no rollback. |
| Promotion SHA differs from the staged SHA | 3 | Hold. Stage the new SHA or promote the staged one. |
| `/status` ok but exact API snapshot differs from expected | 4 | Hold, or rollback if users get wrong data. |
| Stage and prod image IDs differ for one SHA | 4 | Expected; verify prod on its own. |
| No independent running revision | 1 | Hold and ask the owner for Fly release evidence. |

Confirm recovery with the same step 4 checks against the rollback release.

## Example

Prompt: "Can prod go out for `1fa3666`? CI is green."

Decision: CI run passed. [Deploy Fly PROD run 50410291069](https://github.com/agentjido/llmcatalog/actions/runs/50410291069)
failed while building the image: `mix deps.get` could not fetch a git dependency. No
release was created, so production still serves an earlier release whose SHA the site
cannot report.

Result:

```text
Decision: HOLD (image never built; not a bad release)
Candidate: 1fa3666  CI: passed  Image: build failed  Release: none
Running: unknown revision (needs `fly releases --image` from an owner)
Local: .agents/verify full passed, llm_db 2026.12.3, snapshot 2f528e5f84af
Next owner decision: re-run the prod deploy for 1fa3666 (one dispatch), then verify step 4.
```
