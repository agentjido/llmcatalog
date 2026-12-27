# Deploy and recover LLM Catalog

Mike Hostetler owns the release and rollback decisions. A named maintainer
can execute the approved step and record the evidence. Start with read access.
This plan does not grant permission to change Fly, GitHub, secrets or DNS.

| Target | App and host | Config | Trigger and strategy |
| --- | --- | --- | --- |
| Stage | `llmdb-stage` at `stage.llmcatalog.dev` | [Stage TOML](build/llmdb-stage.toml) | [Manual dispatch](.github/workflows/fly-stage.yml), blue-green |
| Production | `llmdb-prod` at `llmcatalog.dev` | [Production TOML](build/llmdb-prod.toml) | [Manual dispatch](.github/workflows/fly-prod.yml), rolling |

**A merge to main does not deploy.** Production runs only when someone
dispatches the production workflow, and each dispatch needs production
approval for one exact commit. The workflow checks out the dispatch SHA and checks it
against the approved SHA and the current main tip. It requires a successful
main push CI run and both Phoenix jobs for that SHA. A missing check, a
skipped lane or an unavailable public GitHub API stops promotion before Fly.
The check uses the public API to keep the existing read-only permissions.

## 1. Identify the candidate

Use a clean checkout of the reviewed PR head from agentjido/llmcatalog.
Use Bash, Git, `gh` with
repository and Actions read access, `flyctl` with read access to both apps,
`jq`, `curl` and the [local build tools](AGENTS.md#agent-scripts). Start in
the repository root. Keep the variables in one shell. Use the PR number
from the release request.

```bash
set -euo pipefail
repo=agentjido/llmcatalog
read -r -p 'Reviewed PR number? ' pr
candidate=$(gh pr view "$pr" -R "$repo" --json headRefOid --jq .headRefOid)
ref=$(gh pr view "$pr" -R "$repo" --json headRefName --jq .headRefName)
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
git show -s --format='%H %T' HEAD
gh pr checks "$pr" -R "$repo"
gh run list -R "$repo" --workflow fly-prod.yml --limit 5
gh run list -R "$repo" --workflow fly-stage.yml --limit 5
grep -E '(:llm_db,|"llm_db" =>)' mix.exs mix.lock
unset LLMDB_CHECKOUT
.agents/preflight --system
.agents/setup
.agents/verify
run=$(ls -d .agents/runs/*-full-* | tail -1)
.agents/summarize --json "$run" > "$run/review.json"
jq -e --arg sha "$candidate" '
  .status == "passed" and .freshness == "current" and .scope == "full"
  and .sha == $sha and .dirty == false and .data.source == "hex"
  and .data.catalog.llm_db_version == .data.llm_db_locked_version
' "$run/review.json"
jq '.data' "$run/review.json"
snapshot=$(jq -er '.data.catalog.snapshot_id' "$run/review.json")
```

Require both [Phoenix lanes](.github/workflows/ci.yml) to pass on the
candidate, Elixir 1.18 with OTP 27 and Elixir 1.20.5 with OTP 29.2.1.
Keep the commit, tree, run links, lock digest, Hex version and checksum,
CDB digest and snapshot ID. The site verifies the catalog in the locked
Hex package at startup. A local `LLMDB_CHECKOUT` is integration evidence only.

The [Dockerfile](Dockerfile) separately downloads and verifies a history
archive and its metadata. Offline tests use fixtures. A missing test history
directory is expected. A missing CDB or a failed production history build
stops the release. Record the expected checkpoint before each build.

```bash
db=agentjido/llmdb
tag=$(gh api "repos/$db/releases?per_page=100" --jq '
  [.[] | select((.draft | not) and (.tag_name | startswith("history-latest-")))]
  | sort_by(.published_at,.created_at,.tag_name) | last.tag_name')
gh release view "$tag" -R "$db" --json assets --jq '.assets[].name'
gh release download "$tag" -R "$db" --pattern 'history-meta-*.json' \
  --output - > "$run/history.json"
checkpoint=$(jq -er '.to_snapshot_id' "$run/history.json")
printf 'catalog %s\nhistory %s %s\n' "$snapshot" "$tag" "$checkpoint"
```

Require a matching `history-*.tar.gz` and `history-meta-*.json` suffix.
The two IDs can differ. History can advance after the image starts because
[HistorySync](lib/petal_boilerplate/history_sync.ex) checks GitHub on startup.
If the checkpoint changes, verify the new pair and record the change before
accepting it. Do not substitute the history ID for the catalog ID.

## 2. Record the current release and recovery target

Use these read-only checks before deployment and after each target changes.
Request access from the owner if a command fails. Never print token values,
full machine configurations, session headers or raw secret lists.

```bash
gh secret list -R "$repo" --json name --jq '.[].name' | grep -x FLY_API_TOKEN
grep -l 'build-secret GITHUB_TOKEN=' .github/workflows/fly-{prod,stage}.yml
grep 'id=GITHUB_TOKEN,required=true' Dockerfile
inspect_app() {
  flyctl releases -a "$1" --image --json |
    jq '.[0:3] | map({Version,Status,ImageRef,CreatedAt})'
  flyctl status -a "$1" --json |
    jq '{Name,Status,Version,machines:[.Machines[] | {
      id,state,region,release:.config.metadata.fly_release_version,
      image:.image_ref.tag,digest:.image_ref.digest,
      sha:.image_ref.labels.GH_SHA,checks:[.checks[]? | .status]}]}'
}
inspect_app llmdb-prod
inspect_app llmdb-stage
```

An administrator can confirm the Fly credential name if access to secret
names is restricted. GitHub supplies the job token as `github.token`.
Both workflows must pass it as the required BuildKit secret `GITHUB_TOKEN`.
Presence alone cannot prove that a credential works.

Record the last healthy production release, full image reference and digest,
`GH_SHA`, configuration at that SHA, exact API snapshot and live history
checkpoint. Run section 4 against the existing site first. Use its known
values as the baseline. Compare the image with the successful build log and
the SHA of that run. Check every serving Machine. Hold if the rollback
target or the link between commit and running image is unknown.
`/status` only returns `ok`. The build does not populate `priv/hash`.

## 3. Stage the reviewed ref

If the stage app, hostname, certificate or access is missing, hold staging
and report the gap. Do not create an app, change credentials or switch to
production as a fallback. Record any separate decision by the owner to
authorize a direct production rollout and the missing stage evidence.

**Remote change, stage approval required.** An operator with Actions write
access can dispatch once for an upstream branch that still names the reviewed
commit. Check pending and running deployments first. Do not send a fork ref
to a privileged workflow.

```bash
test "$(gh pr view "$pr" -R "$repo" --json isCrossRepository --jq .isCrossRepository)" = false
test "$(git ls-remote origin "refs/heads/$ref" | cut -f1)" = "$candidate"
gh workflow run fly-stage.yml -R "$repo" --ref "$ref"
gh run list -R "$repo" --workflow fly-stage.yml --commit "$candidate" --limit 3
```

Use the new run ID for the read-only checks below.

```bash
read -r -p 'Workflow run ID? ' id
gh run watch "$id" -R "$repo" --exit-status
gh run view "$id" -R "$repo" --json headSha,conclusion,url
inspect_app llmdb-stage
```

Match the SHA, image and app. Run section 4 before proposing promotion.

## 4. Verify the target

Use the approved snapshot and checkpoint for the release under test. For
the production baseline, first read and record its own IDs. Set `base` to
`https://stage.llmcatalog.dev` or `https://llmcatalog.dev`. These probes use
public metadata and require no provider keys or inference.

```bash
read -r -p 'Target origin including https:// and no trailing slash? ' base
case "$base" in
  https://stage.llmcatalog.dev|https://llmcatalog.dev) ;;
  *) exit 1 ;;
esac
out=$(mktemp -d)
get_ok() {
  test "$(curl -sS --max-time 30 -o "$out/$2" -w '%{http_code}' "$base$1")" = 200
}
get_ok /status status
test "$(cat "$out/status")" = ok
get_ok /robots.txt robots
cat "$out/robots"
for p in google google_vertex; do
  get_ok "/api/v1/models/$p/gemini-helium" "$p.json"
  jq -e --arg p "$p" --arg s "$snapshot" '
    .snapshot_id == $s and .model.provider == $p and .model.id == "gemini-helium"
    and .model.limits.context > 0 and (.model.pricing.components | length) > 0
  ' "$out/$p.json"
done
get_ok /api/v1/models/openrouter/openai/gpt-5.4 slash.json
jq -e --arg s "$snapshot" '.snapshot_id == $s and .model.provider == "openrouter"
  and .model.id == "openai/gpt-5.4"' "$out/slash.json"
test "$(curl -sS --max-time 30 -o "$out/miss.json" -w '%{http_code}' \
  "$base/api/v1/models/openai/no-such-model")" = 404
get_ok '/api/v1/models/google/gemini-helium?format=definition' model.json
get_ok /schemas/model/v1.json schema.json
jq -e --arg s "$snapshot" '.snapshot_id == $s and .model.provider == "google"
  and .model.id == "gemini-helium"' "$out/model.json"
OUT="$out" MIX_ENV=test mix run --no-start -e '
  read = fn name -> Path.join(System.fetch_env!("OUT"), name) |> File.read!() |> Jason.decode!() end
  schema = read.("schema.json")
  true = schema == Jason.decode!(File.read!("priv/schemas/model-v1.json"))
  {:ok, _} = JSV.validate(read.("model.json"), JSV.build!(schema))
  for provider <- [:google, :google_vertex] do
    {:ok, model} = LLMDB.model(provider, "gemini-helium", match: :exact, catalog: :base)
    fields = model |> Map.take([:limits, :cost, :pricing]) |> Jason.encode!() |> Jason.decode!()
    ^fields = Map.take(read.("#{provider}.json")["model"], Map.keys(fields))
  end'
get_ok '/api/v1/history/recent?limit=1' history.json
jq -e --arg c "$checkpoint" '.meta.to_ref == $c and (.events | length) == 1' "$out/history.json"
check_mcp() {
  test "$(curl -sS --max-time 30 -o "$out/mcp.json" -w '%{http_code}' \
    -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
    --data '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"release-check","version":"1"}}}' \
    "$1/api/mcp")" = 200
  jq -e '.result.protocolVersion == "2025-11-25"
    and .result.serverInfo.name == "io.github.agentjido/llmcatalog"' "$out/mcp.json"
}
check_mcp "$base"
```

- Open `/` in a browser. Check styles, icons and scripts. Change a filter,
  open a model and go back. Require a connected LiveView with no reconnect
  loop. Compare both Helium model pages with their API responses. Check
  `/history` for the same recent event.
- Stage must stay on `stage.llmcatalog.dev`. Require indexing disabled,
  a wildcard `Disallow: /` and noindex. Production must use the apex
  canonical host and allow public browsing. Fly secrets can override TOML.
- In production, run the [domain checks](llmcatalog_runbook.md). Require one
  `308` to `https://llmcatalog.dev/history?limit=1` for each GET and HEAD.
  Confirm the target returns 200. Legacy MCP must return 200 directly.

```bash
test "$base" = https://llmcatalog.dev
for host in llmdb.xyz www.llmdb.xyz www.llmcatalog.dev; do
  url="https://$host/history?limit=1"
  curl -sS --max-time 30 -o /dev/null -w '%{http_code} %{redirect_url}\n' "$url"
  curl -sSI --max-time 30 -o /dev/null -w '%{http_code} %{redirect_url}\n' "$url"
done
check_mcp https://llmdb.xyz
```

If the [SQLite pilot](README.md#sqlite-pilot) is enabled, verify its immutable
file and manifest, checksum, schema, source revision, mode and checkpoint.
Compare exact results against the CDB in `history_and_exact` mode. Retain
the previous pair. Leave SQLite disabled if the target does not use it.

## 5. Decide and observe

Recommend **go** only when the candidate, data and rollback target are
verified, CI is green, and stage passed or the owner explicitly approved
a direct rollout. Record the operator and the approval for this exact ref.

Stop on a failed probe, unknown revision, changed inputs, stale checks,
wrong target or a deployment already in progress. Record the failed step
and ask Mike to decide. A changed SHA between stage and promotion needs
a new decision. Restage changed content. For a squash merge, compare the
tree and require approval for the new commit identity. Production starts
only on dispatch, so resolve expected SHA changes **before** dispatching.
If `main` moves after the dispatch, check which image actually reached traffic.

**Remote change, merge rights required.** Merging does not deploy. Merge only
the reviewed head. Include the PR number in the record. Then require push CI
to pass on the merge SHA and confirm that no production run started for it.

```bash
gh pr checks "$pr" -R "$repo"
gh pr merge "$pr" -R "$repo" --squash --match-head-commit "$candidate"
shipped=$(gh pr view "$pr" -R "$repo" --json mergeCommit --jq .mergeCommit.oid)
git fetch origin main
git diff --exit-code "$candidate" "$shipped"
gh run list -R "$repo" --commit "$shipped" --branch main
```

**Remote change, production approval required.** An operator with Actions write
access can dispatch once for the approved merge SHA. Dispatch only while `main`
still names that SHA and no production run is queued or running.

```bash
gh run list -R "$repo" --workflow fly-prod.yml --limit 5
test "$(git ls-remote origin refs/heads/main | cut -f1)" = "$shipped"
gh workflow run fly-prod.yml -R "$repo" --ref main -f sha="$shipped"
gh run list -R "$repo" --workflow fly-prod.yml --commit "$shipped" --limit 3 \
  --json databaseId,displayTitle,headSha,status,conclusion,url
```

The following checks are read-only on GitHub and Fly. Use the new run ID.
Check the run through completion. Match its head SHA to the approved merge SHA
and the Fly image tag and digest to the production build log.

```bash
read -r -p 'Workflow run ID? ' id
gh run watch "$id" -R "$repo" --exit-status
gh run view "$id" -R "$repo" --json headSha,conclusion,url
inspect_app llmdb-prod
```

Stage and production build separate images. Record both digests, even for
the same source SHA. Recheck every Machine, `/status` and section 4 at
rollout completion and after ten minutes. During this period check Fly
health at least once per minute. Stop immediately on persistent restarts,
unhealthy Machines, repeat 5xx responses or wrong data. Record timestamps,
the actual release and the decision. A failed pre-release build needs no
rollback if the verified old image still serves traffic.

Do not rerun a production job. The workflow rejects reruns and duplicate
promotions of a successful SHA. If a previous run reached the Fly step
and failed or stopped, check the live machines and release history first.
Use section 6 for recovery. A new release needs a new reviewed commit and
approval. If a check stopped the run before Fly, resolve the cause and
obtain fresh approval before another dispatch. Keep the GitHub run records
for duplicate detection.

For an offline check, run `node --test .github/scripts/promotion.test.mjs`.
This uses simulated GitHub responses and requires no Fly credentials.

## 6. Recover

If a bad release is live, stop promotions and recommend rollback to the
recorded healthy image. Confirm access to the image, the original Fly
configuration, the CDB revision and the previous verified history bundle.
Confirm any external SQLite pair and relevant secret versions with the
owner. An image rollback cannot restore external data or settings by itself.
History can sync again on startup. If a bad history release is the cause,
hold for a separately approved history recovery and verify the checkpoint.

**Remote change, explicit rollback approval and Fly deploy access required.**
Use the values captured in section 2. Never rebuild an old branch as a
substitute for the verified image. See [Fly image deployment](https://fly.io/docs/flyctl/deploy/).

```bash
read -r -p 'Verified rollback source SHA? ' good_sha
read -r -p 'Verified llmdb-prod image digest including sha256 prefix? ' digest
[[ "$good_sha" =~ ^[0-9a-f]{40}$ && "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]
git show "$good_sha:build/llmdb-prod.toml" > "$out/rollback.toml"
flyctl deploy -a llmdb-prod -c "$out/rollback.toml" --strategy rolling \
  --image "registry.fly.io/llmdb-prod@$digest"
inspect_app llmdb-prod
```

A recovery creates a new release number. Check the previous digest and
source label on every Machine. Repeat section 4 against the restored
package, checkpoint and optional SQLite pair. Repeat the observation
period. Escalate any mismatch to Mike. Record the recovery release and
the first failing check before planning a new candidate.

## Paper exercises and limits

| Evidence | Decision |
| --- | --- |
| [CI passed](https://github.com/agentjido/llmcatalog/actions/runs/50410291164) for `1fa36663`. [The production build](https://github.com/agentjido/llmcatalog/actions/runs/50410291069) hit a Heroicons Git SSL timeout during `mix deps.get`. | Hold at the image build. [The prior successful run](https://github.com/agentjido/llmcatalog/actions/runs/50410283347) built `57b020ba`. Verify the live digest and label before assuming it still serves. No rollback for an image that never built. |
| The staged SHA is A. The candidate is now B. | Hold before promotion. Check the diff, obtain approval and test the new candidate. A different image for the same SHA still needs its own production checks. |
| `/status` returns `ok` but the exact API serves snapshot B instead of A. | Hold at section 4 on stage. If this is the live production release, recommend rollback. Confirm recovery with the digest, exact snapshot A, history, redirects and MCP. |
| Fly credentials or the running SHA are unavailable. | Hold. The owner must supply release evidence or read access. CI cannot identify the running image. |

On 2026-12-22 the read-only Fly check could not find `llmdb-stage`.
Stage access, certificates, capacity for blue-green overlap and rollback
execution remain unverified. These exercises did not dispatch a workflow
or change infrastructure.
