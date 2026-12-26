---
name: llmcatalog-data-update
description: "Decide whether a published llm_db Hex release contains a requested model or data correction and whether llmcatalog.dev can adopt it. Use for LLMDB version bumps, missing models, wrong prices or limits. Stops before merge or deploy."
---

# llmcatalog data update

A merge in LLMDB, a new Hex package and a live website are three separate events. This
skill proves the second and prepares the third. Background:
[catalog and history design](../../../README.md#packaged-catalog).

Do not use it for release timing or rollback. "Is prod serving the new snapshot?" belongs
to [llmcatalog-deploy](../llmcatalog-deploy/SKILL.md).

## Procedure

1. **Start from the request.** Write down the exact `provider/model_id` pairs or fields.
   Read the requirement in `mix.exs` and the locked version and checksum in `mix.lock`.
   Check open PRs and recent bot commits: the
   [update workflow](../../../.github/workflows/check-llmdb-update.yml) commits
   `mix.exs` and `mix.lock` directly to the branch it runs on, which is `main` on schedule.
   Reuse a matching candidate.
2. **Check the locked release first.** Run `.agents/verify --quick`, then
   `.agents/summarize --json <run-dir>` for `data.catalog.snapshot_id` and `cdb_sha256`.
   Read each requested offer from the packaged CDB:

   ```sh
   MIX_ENV=test mix run -e 'IO.inspect(LLMDB.model(:google_vertex, "gemini-helium", match: :exact, catalog: :base, with_revision: true))'
   ```

   If the locked release already has the change, report a no-op.
3. **Check the published package.** Name the Hex version. A release tag or LLMDB merge
   does not prove the package contains a later change. Verify the package checksum
   against `mix.lock` after the bump and read the offer from that package's CDB. An
   `LLMDB_CHECKOUT` run (`--local-integration`), a source snapshot or the separate history
   archive is not proof of the published package.
4. **Update only when authorized.** Change the requirement, run
   `mix deps.update llm_db` and keep the smallest `mix.exs` and `mix.lock` diff. Review
   every transitive change. Run `.agents/setup`, then `.agents/verify`. For each offer,
   compare the browse page and the exact API response, including limits and pricing,
   with the packaged record. Also check a miss, an ID with slashes,
   `?format=definition` and history availability. Keep the SQLite pilot working when it
   is configured. Use [the exact model tests](../../../test/petal_boilerplate_web/controllers/model_metadata_controller_test.exs)
   and [the catalog artifact tests](../../../test/petal_boilerplate/catalog_artifact_test.exs).
5. **Hand off.** Return adopt, hold or no-op with before and after evidence and pass the
   candidate SHA to llmcatalog-deploy ([#163](https://github.com/agentjido/llmcatalog/issues/163),
   [deployment and recovery plan](../../../DEPLOYMENT.md)). Stop before merge.
   A merge does not deploy; production promotion is a separate approved dispatch.

## Results

| Finding | Result |
| --- | --- |
| Locked package already has the offer and values | No-op, no dependency bump |
| Newest Hex package lacks the change, or the change is only merged in LLMDB | Hold until a package contains it |
| Only a local checkout shows the change | Hold; local results are not package proof |
| Package has it and full verify passes after a minimal bump | Adopt; hand off to deploy |

## Example

Prompt: "Make sure Gemini Helium shows correct prices for both Google and Vertex."

Decision: The lock lists `llm_db 2026.12.3`. Quick verify passed on snapshot
`2f528e5f84af`. Each offer was read from the packaged CDB and compared with a local
exact API response for the same provider. The
[Helium page test](../../../test/petal_boilerplate_web/live/model_release_test.exs)
covers both pages.

Result:

```text
Decision: NO-OP (locked package already current)
llm_db: 2026.12.3 (Hex, lock checksum 38bb6f2a…)  snapshot: 2f528e5f84af
google:gemini-helium         in $1.50 out $7.50 cache $0.075 /M  context 1,048,576
google_vertex:gemini-helium  in $1.50 out $7.50 cache $0.075 /M  context 1,048,576
Exact API: both GET /api/v1/models/{provider}/gemini-helium return 200 with these values
Next: none. If a value is wrong, hold for an LLMDB release that fixes it.
```
