# LLM Catalog

Browse and compare LLM model metadata at [llmcatalog.dev](https://llmcatalog.dev).
The catalog is powered by the [llm_db](https://github.com/agentjido/llmdb) Elixir package.

Browse and compare LLM models with capability-aware filtering.

## Features

- Browse models from all major LLM providers (OpenAI, Anthropic, Google, Mistral, and more)
- Filter by capabilities (chat, tools, JSON, streaming, reasoning, embeddings)
- Filter by input modalities (text, image, audio)
- Filter by context window, output limits, and pricing
- Sort by any column
- Mobile-friendly card view
- Dark mode support

## Powered by llm_db

This site is powered by [llm_db](https://hex.pm/packages/llm_db), an Elixir package providing LLM model metadata with fast, capability-aware lookups.

The site uses the CDB in the LLMDB Hex package. The lockfile pins the exact
version. The dependency update workflow checks Hex for new releases.

To test a local Git checkout, set the path to the directory that contains
the LLMDB `mix.exs`. The site uses a separate `_build/llmdb-checkout.lock`.
Run the following commands from the site directory.

```sh
export LLMDB_CHECKOUT=/absolute/path/to/llmdb
.agents/setup --local-integration
.agents/verify --local-integration
unset LLMDB_CHECKOUT
.agents/setup
```

For an unpacked Hex package, set `LLMDB_CHECKOUT` to its directory and
run `mix deps.get` and `mix test` directly. Unset the variable afterwards.
Only use the default locked Hex run as evidence for a release.

### Download one model definition

Open a model page and select **Download model JSON**. For example, the
[Astra definition](https://llmcatalog.dev/api/v1/models/openai/gpt-6.3-astra?format=definition)
contains the exact provider, model ID and snapshot ID. The default API response
is unchanged. Validate the file against the [v1 schema](https://llmcatalog.dev/schemas/model/v1.json).
Commit `model.json` with the application. Test the ID, limits and pricing
before you deploy it. To update the definition, download it again and review
the Git diff. Keep credentials and endpoint overrides in the application.

### Packaged catalog

LLMDB verifies the CDB checksum and source revision at startup. The site
caches provider and model lists for browsing. Exact requests use the base
CDB and return its snapshot ID. A missing or invalid CDB stops startup.
The site does not download a separate catalog from GitHub.

The site reads history from a separate GitHub release. It checks the archive
against its matching metadata before it replaces the local checkpoint.

`GET /api/v1/models/{provider}/{model_id}` returns the exact offer, the
snapshot ID, and the response schema version. Keep the slash segments in IDs
such as `openai/gpt-5.4` for OpenRouter.

### SQLite pilot

Keep the packaged CDB and history bundle available during the pilot. Use the
SQLite file and its manifest built from the matching snapshot and history
checkpoint. The site opens the SQLite file in read-only mode and verifies the
file checksum, schema, source revision, and history checkpoint before use.
Keep each SQLite file unchanged while it is active or retained for rollback.

Set `CATALOG_SQLITE_PATH` to the file and `CATALOG_SQLITE_MANIFEST` to the
manifest. The default manifest path adds `.manifest.json` to the SQLite path.
Start with `CATALOG_SQLITE_MODE=history` for the history pilot. Use
`CATALOG_SQLITE_MODE=history_and_exact` after comparing the HTTP v1 responses
for that artifact, including pricing and expected misses. Browse uses the
existing catalog data in both modes.

Check the revision in an exact model response and in the history metadata
after startup. A failed activation keeps the last active generation. To roll
back within the same process, call `PetalBoilerplate.CatalogSQLite.rollback/0`.
To roll back a deployment, restore the last verified file and manifest or
clear `CATALOG_SQLITE_PATH` and restart with the packaged CDB and history bundle.

### Example Usage

```elixir
# List all providers
LLMDB.providers()

# List all models
LLMDB.models()

# Find models with specific capabilities
LLMDB.models()
|> Enum.filter(fn model ->
  caps = model.capabilities || %{}
  caps[:chat] == true and get_in(caps, [:tools, :enabled]) == true
end)
```

## Development

### Prerequisites

- Elixir 1.18 on OTP 27 or Elixir 1.20.5 on OTP 29.2.1
- Node.js 20.11 or later, pkg-config and libvips

Use the [agent scripts](AGENTS.md#agent-scripts) for locked setup, offline checks and
local integration. The application does not need a database.

### Setup

```bash
# Install dependencies
mix deps.get

# Build assets
mix assets.build

# Start the server
mix phx.server
```

Visit [http://localhost:4000](http://localhost:4000) to see the app.

### Running in IEx

```bash
iex -S mix phx.server
```

## Deployment

A merge to `main` does not deploy. Production deploys to `llmdb-prod` only when
the `Deploy Fly PROD` workflow is dispatched manually. Read the
[deployment and recovery plan](DEPLOYMENT.md) before you dispatch it. See the
[domain runbook](llmcatalog_runbook.md) for redirects and the legacy MCP endpoint.

### Environment Variables

- `SECRET_KEY_BASE` - Required for production
- `PHX_HOST` - The public hostname (production: `llmcatalog.dev`)
- `CANONICAL_HOST` - The hostname used for permanent redirects
- `PORT` - The port to listen on (default: 4000)
- `ENABLE_ANALYTICS` - Set to `true`, `1`, or `yes` to enable Plausible analytics; all other values disable it

When analytics are enabled, the model catalog sends these custom events through the first-party Plausible proxy:

- `Model Search` - Allowlisted catalog value, active filter state, and result count
- `Model Filter` - Changed control, active filter state, sort state, and result count

Search analytics use an exact allowlist generated from the current catalog. Exact provider names or IDs are sent as canonical `provider:<name>` values. Exact model names or IDs are sent as canonical `model:<name>` values. Blank searches are sent as `none`. All partial, unknown, or arbitrary text is sent only as `other`; unmatched raw text is never sent. Configure the event goals and custom properties in the Plausible site settings after the first events arrive.

## License

Apache-2.0
