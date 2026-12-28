# LLM Catalog

[![llmcatalog.dev](https://img.shields.io/badge/site-llmcatalog.dev-2563eb.svg)](https://llmcatalog.dev)
[![CI](https://github.com/agentjido/llmcatalog/actions/workflows/ci.yml/badge.svg)](https://github.com/agentjido/llmcatalog/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/agentjido/llmcatalog.svg)](https://github.com/agentjido/llmcatalog/blob/main/LICENSE)
[![Ecosystem](https://img.shields.io/badge/ecosystem-jido.run-0ea5e9.svg)](https://jido.run/ecosystem)
[![Discord](https://img.shields.io/badge/discord-join-5865F2.svg?logo=discord&logoColor=white)](https://jido.run/discord)

LLM Catalog is the open-source Phoenix LiveView application behind
[llmcatalog.dev](https://llmcatalog.dev), where developers and AI agents
compare large language models. It puts prices, capabilities, context windows
and modalities from hundreds of providers in one filterable table, a JSON API,
Markdown pages and an MCP server, with no API key.

This repository runs the site and is not on Hex. To look up model metadata in
your own application, use the [LLM DB](https://github.com/agentjido/llmdb)
library. Neither needs Jido.
[Developer resources](https://llmcatalog.dev/developers) · [Jido ecosystem](https://jido.run/ecosystem)

> **Status:** The site is live and maintained but has no versioned releases.
> llmcatalog.dev runs the last `main` commit a maintainer approved for
> production, so `main` can be ahead of the live site.

## Why LLM Catalog?

Provider documentation spreads prices, limits and capabilities across many
pages and formats, so comparing models by hand is slow, and code that needs
those facts ends up scraping. LLM Catalog serves one verified LLM DB snapshot
to people and to software:

- Filter models by provider, capability, context and price, and share the
  result as a link. See [Share a filtered model list](#share-a-filtered-model-list).
- Read one model as JSON tagged with its catalog snapshot. See
  [Fetch one model as JSON](#fetch-one-model-as-json).
- Download a model definition that validates against a published JSON Schema.
  See [Download and validate a model definition](#download-and-validate-a-model-definition).
- Give agents Markdown pages and a read-only MCP server. See
  [Read a page as Markdown](#read-a-page-as-markdown) and
  [Query the catalog over MCP](#query-the-catalog-over-mcp).
- See what changed in a model's record over time. See
  [Follow a model's changes](#follow-a-models-changes).

## Requirements

- Elixir 1.18 or later and a matching Erlang/OTP; the tested pairs are in
  [Versions and support](#versions-and-support). No database or API key.
- libvips and pkg-config, which the Open Graph image renderer links against.
- Network access to hex.pm, GitHub and registry.npmjs.org on first setup.

## Installation

Clone the repository and run the setup alias. `VIX_COMPILATION_MODE` tells
the image library to use your system libvips, as CI and the Docker image do.

```sh
git clone https://github.com/agentjido/llmcatalog.git
cd llmcatalog
export VIX_COMPILATION_MODE=PLATFORM_PROVIDED_LIBVIPS
mix setup
```

`mix setup` fetches the locked dependencies, downloads the Tailwind and
esbuild binaries into `_build/` and builds the assets. If Mix asks to install
Hex or rebar3, answer yes. Keep `VIX_COMPILATION_MODE` set in any shell that
compiles the app.

## Quick start

Start the development server from the repository root:

```sh
mix phx.server
```

The log ends with `Access PetalBoilerplateWeb.Endpoint at http://localhost:4000`.
Open [http://localhost:4000](http://localhost:4000). The header shows the LLM
DB version in use, such as `v2026.12.3`, with the model and provider counts,
and below it a **Models** table sorted by **Trending**, with filter buttons
such as **Anthropic**, **Tools** and **100K+** above it. To get an IEx shell
inside the running app, start it with `iex -S mix phx.server` instead.

On startup the server also downloads the latest model history bundle, about
85 MB, from the [LLM DB releases](https://github.com/agentjido/llmdb/releases)
into your system temporary directory. Set `LLMDB_HISTORY_DIR` to keep it
elsewhere. Browsing works before the download finishes; the history pages and
API need it.

## How the site gets its data

LLM Catalog has no database. All model data comes from the LLM DB Hex
package, and model history comes from a separate LLM DB release:

```text
llm_db Hex package (version locked in mix.lock)
  -> packaged catalog, checksum and source revision verified at startup
  -> provider and model lists cached for browsing and filtering
  -> exact lookups read the packaged catalog and return its snapshot ID

history-latest-* release of agentjido/llmdb
  -> archive checked against its metadata file
  -> replaces the local history checkpoint
  -> /history pages and /api/v1/history
```

A missing or invalid packaged catalog stops startup; the site never downloads
a separate catalog from GitHub. A failed history download leaves browsing and
model lookups working. The site owns the pages, filters, API and MCP server;
LLM DB owns the data. To change a model's facts, correct them in LLM DB.

## Examples

Each example runs against the local server from the
[Quick start](#quick-start) on `http://localhost:4000`. The same paths work on
`https://llmcatalog.dev`. The command-line examples use `curl` and `jq`. They
only read data, and the API allows 120 requests a minute per client.

### Share a filtered model list

Every filter is stored in the page URL, so a link reproduces the view. Open
this link to list Anthropic models that call tools and accept at least 200,000
tokens of context:

```text
http://localhost:4000/?providers=anthropic&caps=tools&ctx=200000
```

The page shows **Anthropic**, **Tools** and **Ctx ≥ 200K** chips above a
shorter **Models** table, with a count such as `13 of 11612`. Change any
filter in the page and the URL updates with it. The sort menu reorders the
list, for example by newest release, recent change or provider name. On a
phone the table becomes cards, and the moon icon in the header switches to
dark mode. The [catalog home page](https://llmcatalog.dev) has the same
controls.

### Fetch one model as JSON

`GET /api/v1/models/{provider}/{model_id}` returns one exact model record, the
response schema version and the ID of the catalog snapshot it came from:

```sh
curl -s http://localhost:4000/api/v1/models/anthropic/claude-sonnet-5-5 \
  | jq '{snapshot_id, id: .model.id, limits: .model.limits, cost: .model.cost}'
```

```json
{
  "snapshot_id": "2f528e5f84af09f937a5da92e08958a0e36a71c32419f54fdd83360ea5703c5d",
  "id": "claude-sonnet-5-5",
  "limits": { "input": 1000000, "output": 128000, "context": 1000000 },
  "cost": { "input": 2.0, "output": 10.0, "cache_read": 0.1, "cache_write": 2.5 }
}
```

Costs are US dollars per million tokens. The values and snapshot ID change
with the locked LLM DB version. An unknown ID returns `404` with a JSON
problem body that explains how to fix the request. Keep slash segments in IDs,
as in `/api/v1/models/openrouter/openai/gpt-5.4`. The
[OpenAPI document](https://llmcatalog.dev/openapi.json) describes every
endpoint.

### Download and validate a model definition

Add `?format=definition` to get a file you can commit with an application. It
carries a `$schema` link to the
[v1 model schema](https://llmcatalog.dev/schemas/model/v1.json). This example
writes `model.json` and `model-v1.schema.json` to the current directory and
validates with `ajv-cli`, which `npx` downloads from npm on first use:

```sh
curl -s -o model.json \
  "http://localhost:4000/api/v1/models/anthropic/claude-sonnet-5-5?format=definition"
curl -s -o model-v1.schema.json http://localhost:4000/schemas/model/v1.json
npx --yes ajv-cli@5 validate --spec=draft2020 -s model-v1.schema.json -d model.json
```

The last command prints `model.json valid`. The file holds the exact provider,
model ID and snapshot ID; the default API response is unchanged. On a model
page, **Download model JSON** saves the same file. Test the ID, limits and
pricing before you deploy with it, keep credentials and endpoint overrides in
the application, and download the file again to update it, reviewing the Git
diff.

### Read a page as Markdown

Agents can request compact Markdown instead of HTML. Send
`Accept: text/markdown`, or add `.md` to a supported page path:

```sh
curl -s -H 'Accept: text/markdown' http://localhost:4000/models/openai/gpt-4o \
  | sed -n '9,14p'
```

```text
# GPT-4o

- Provider: openai
- Model ID: `gpt-4o`
- Family: N/A
- Deprecated: Yes
```

The page continues with limits, prices, modalities and capabilities.
[`/llms.txt`](https://llmcatalog.dev/llms.txt) gives retrieval guidance and
[`/sitemap.xml`](https://llmcatalog.dev/sitemap.xml) lists the public pages.

### Query the catalog over MCP

`POST /api/mcp` is a stateless, read-only MCP server with three tools:
`query_models`, `get_model` and `list_providers`. An MCP client connects to
`https://llmcatalog.dev/api/mcp`. This raw request shows what a client sends:

```sh
curl -s http://localhost:4000/api/mcp \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H 'MCP-Protocol-Version: 2026-07-28' \
  -H 'Mcp-Method: tools/call' \
  -H 'Mcp-Name: query_models' \
  -d @- <<'JSON' | jq -c '.result.structuredContent | {count, ids: [.models[].id]}'
{"jsonrpc": "2.0", "id": 1, "method": "tools/call",
 "params": {"name": "query_models",
            "arguments": {"provider": "anthropic", "capabilities": {"tools": true}, "limit": 3},
            "_meta": {"io.modelcontextprotocol/protocolVersion": "2026-07-28",
                      "io.modelcontextprotocol/clientCapabilities": {},
                      "io.modelcontextprotocol/clientInfo": {"name": "readme", "version": "1.0"}}}}
JSON
```

```json
{"count":3,"ids":["claude-sonnet-5-5","claude-sonnet-5","claude-sonnet-4-6"]}
```

The model IDs depend on the catalog version. The
[MCP server card](https://llmcatalog.dev/.well-known/mcp/server-card.json)
and [developer resources](https://llmcatalog.dev/developers) describe each
tool's arguments.

### Follow a model's changes

`GET /api/v1/history/{provider}/{model_id}` returns the most recent `limit`
changes to one model's record, oldest first. It needs the history bundle that
the server downloads at startup:

```sh
curl -s "http://localhost:4000/api/v1/history/openai/gpt-4o?limit=2" \
  | jq -c '.events[] | {captured_at, changes: [.changes[] | "\(.op) \(.path)"]}'
```

```text
{"captured_at":"2026-12-18T20:34:22.749036Z","changes":["replace deprecated","replace lifecycle"]}
{"captured_at":"2026-12-22T19:29:13.681815Z","changes":["replace knowledge"]}
```

Each change also carries `before` and `after` values.
`/api/v1/history/recent` lists the latest changes across all models, and the
[history page](https://llmcatalog.dev/history) shows them in the browser.

### Check an LLM DB change against the site

This one is for LLM DB maintainers. To test a local Git checkout of LLM DB,
point `LLMDB_CHECKOUT` at the directory that holds its `mix.exs` and run the
agent scripts from the repository root. They use `MIX_ENV=test`, write only
`deps/`, `_build/` and `.agents/runs/`, and need Node.js 20.11 or later for
one test:

```sh
export LLMDB_CHECKOUT=/absolute/path/to/llmdb
.agents/setup --local-integration
.agents/verify --local-integration
unset LLMDB_CHECKOUT
.agents/setup
```

Setup ends with `passed: setup on <commit>, checkout catalog <snapshot ID>`,
and verify lists each check as `passed` or `failed`. The checkout resolves its
dependencies in a separate `_build/llmdb-checkout.lock`, so `mix.lock` stays
unchanged. The last two commands return to the locked Hex release, the only
run that counts as release evidence. For an unpacked Hex package, set
`LLMDB_CHECKOUT` to its directory, run `mix deps.get` and `mix test` directly,
then unset it. The
[agent scripts guide](https://github.com/agentjido/llmcatalog/blob/main/AGENTS.md#agent-scripts)
covers the other scripts and their exit codes.

## Configuration and deployment

Local development needs no configuration. Production reads its settings from
environment variables in
[`config/runtime.exs`](https://github.com/agentjido/llmcatalog/blob/main/config/runtime.exs).
This runs a production build on your machine. It binds port 4001 on all
interfaces and redirects requests for other hosts to HTTPS:

```sh
export SECRET_KEY_BASE="$(mix phx.gen.secret)"
export PHX_HOST=localhost PORT=4001
MIX_ENV=prod mix assets.deploy
MIX_ENV=prod mix phx.server
```

| Variable | Purpose |
| --- | --- |
| `SECRET_KEY_BASE` | Required in production. Signs cookies; generate it with `mix phx.gen.secret`. |
| `PHX_HOST` | Public hostname, `llmcatalog.dev` in production. |
| `CANONICAL_HOST` | Hostname that permanent redirects point to. |
| `PORT` | Listening port, 4000 by default. |
| `ENABLE_ANALYTICS` | `true`, `1` or `yes` turns on Plausible analytics; any other value turns it off. |
| `LLMDB_HISTORY_DIR` | Where the history bundle is stored, the system temporary directory by default. |

### Analytics events

With analytics on, the catalog sends two custom events through the
first-party Plausible proxy. `Model Search` carries an allowlisted catalog
value, the active filters and the result count. `Model Filter` carries the
changed control, the active filters, the sort and the result count. Searches
that exactly match a provider or model name or ID are sent as
`provider:<name>` or `model:<name>`, a blank search as `none`, and all other
text only as `other`; unmatched text is never sent. Configure the event goals
and custom properties in the Plausible site settings after the first events
arrive. The [privacy policy](https://llmcatalog.dev/privacy) states the same
rules for visitors.

### SQLite pilot

The pilot serves history, and optionally exact lookups, from a read-only
SQLite file built from the matching catalog snapshot and history checkpoint.
Keep the packaged catalog and history bundle available while it runs. Set
`CATALOG_SQLITE_PATH` to the file and `CATALOG_SQLITE_MANIFEST` to its
manifest, which defaults to the file path plus `.manifest.json`. Start with
`CATALOG_SQLITE_MODE=history`. Switch to `history_and_exact` only after
comparing the v1 HTTP responses for that file, including pricing and expected
misses. Browsing uses the packaged catalog in both modes.

The site verifies the file checksum, schema, source revision and history
checkpoint before use, and a failed activation keeps the last active file.
Keep each file unchanged while it is active or retained for rollback. After
startup, check the revision in an exact model response and in the history
metadata. To roll back in the running node, call
`PetalBoilerplate.CatalogSQLite.rollback/0`. To roll back a deployment,
restore the last verified file and manifest, or clear `CATALOG_SQLITE_PATH`
and restart on the packaged catalog and history bundle.

### Deploying llmcatalog.dev

A merge to `main` does not deploy. Production (`llmdb-prod`) changes only when
a maintainer dispatches the **Deploy Fly PROD** workflow for an approved
`main` commit. Read the
[deployment and recovery plan](https://github.com/agentjido/llmcatalog/blob/main/DEPLOYMENT.md)
before dispatching, and the
[domain runbook](https://github.com/agentjido/llmcatalog/blob/main/llmcatalog_runbook.md)
for redirects and the legacy MCP endpoint.

## When to use something else

- To read model metadata inside an Elixir application, add
  [LLM DB](https://hex.pm/packages/llm_db) as a dependency instead of calling
  this site. It ships the same catalog and works offline.
- For a Node.js or TypeScript application, use the
  [`@agentjido/llmdb`](https://www.npmjs.com/package/@agentjido/llmdb) npm
  package, released alongside LLM DB.
- To browse or call the API without changing the site, use
  [llmcatalog.dev](https://llmcatalog.dev) rather than a local copy.
- For a purchase or production routing decision, confirm prices, limits and
  availability with the provider; catalog values can lag a provider change.

## Documentation

- [Developer resources](https://llmcatalog.dev/developers): the API, MCP
  server, Markdown pages and history API, with error formats.
- [OpenAPI document](https://llmcatalog.dev/openapi.json): every public
  endpoint and response schema.
- [LLM DB documentation](https://hexdocs.pm/llm_db/): the library and data
  model behind the catalog.
- [Agent scripts](https://github.com/agentjido/llmcatalog/blob/main/AGENTS.md#agent-scripts):
  locked setup, offline checks, benchmarks and run summaries.
- [Deployment and recovery plan](https://github.com/agentjido/llmcatalog/blob/main/DEPLOYMENT.md):
  how a reviewed commit reaches production and how to roll back.

## Versions and support

- **Releases:** LLM Catalog is an application with no versioned releases.
  `main` is the only maintained line, and llmcatalog.dev runs an approved
  `main` commit. Fixes land on `main`; no older line receives them.
- **Elixir and OTP:** `mix.exs` requires Elixir `~> 1.18`. CI tests Elixir
  1.18 on OTP 27 and Elixir 1.20.5 on OTP 29.2.1, which `.tool-versions` pins.
  No database is needed.
- **Catalog data:** `mix.lock` pins the LLM DB release, currently 2026.12.3
  (`{:llm_db, "~> 2026.12.3"}`). A daily workflow checks Hex for newer releases.
- **Security:** report vulnerabilities through
  [GitHub private vulnerability reporting](https://github.com/agentjido/llmcatalog/security/advisories/new),
  not in a public issue. The
  [security policy](https://github.com/agentjido/llmcatalog/blob/main/SECURITY.md)
  says what to include and what to expect.
- **Changes:** Git history is the changelog. The
  [commit history on `main`](https://github.com/agentjido/llmcatalog/commits/main)
  records each change.

## Community and contributing

- [Join the Jido Discord](https://jido.run/discord) for questions and discussion.
- [Report a site or API problem](https://github.com/agentjido/llmcatalog/issues).
- [Correct model data](https://github.com/agentjido/llmdb/issues/new?template=model_metadata.yml)
  in LLM DB, with a public provider source.
- Before opening a pull request, run `.agents/verify` as the
  [agent scripts guide](https://github.com/agentjido/llmcatalog/blob/main/AGENTS.md#agent-scripts)
  describes.

## License

[Apache-2.0](https://github.com/agentjido/llmcatalog/blob/main/LICENSE)
