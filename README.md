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

Add it to your project:

```elixir
def deps do
  [
    {:llm_db, "~> 2026.12"}
  ]
end
```

This site consumes the Hex release in [`mix.exs`](mix.exs). The lockfile pins
the exact `llm_db` version. At startup, the site syncs the latest complete
history release into its local cache.

To test an unpublished package, prepare the same files as the LLMDB
release workflow. From the LLMDB checkout, run:

```sh
mkdir -p /tmp/llmdb-release
node scripts/catalog-release.mjs prepare 2026.12.1 priv/llm_db/snapshot.json /tmp/llmdb-release
```

From the site checkout, set `LLMDB_CHECKOUT` to the absolute path of the LLMDB
checkout and `LLMDB_CATALOG_DIR=/tmp/llmdb-release` for Mix. Use the version in
the LLMDB checkout's `mix.exs` when preparing the files.

### Download one model definition

Open a model page and select **Download model JSON**. For example, the
[Astra definition](https://llmcatalog.dev/api/v1/models/openai/gpt-6.3-astra?format=definition)
contains the exact provider, model ID and snapshot ID. The default API response
is unchanged. Validate the file against the [v1 schema](https://llmcatalog.dev/schemas/model/v1.json).
Commit `model.json` with the application. Test the ID, limits and pricing
before you deploy it. To update the definition, download it again and review
the Git diff. Keep credentials and endpoint overrides in the application.

### Full catalog release

`mix catalog.pin --update` takes the exact Hex version from `mix.lock` and
checks the full catalog from that GitHub release. Check in the generated
`priv/llm_db/catalog-manifest.json` with the dependency update. The Docker
build uses the pin to verify and include the full catalog. Site startup loads
that local file and stops if the pin or file fails verification.

The site reads history from a separate GitHub release. It checks the archive
against its matching metadata before it replaces the local checkpoint.

`GET /api/v1/models/{provider}/{model_id}` returns the exact offer, the
snapshot ID, and the response schema version. Keep the slash segments in IDs
such as `openai/gpt-3.5-turbo-0613` for OpenRouter.

### SQLite pilot

Keep the pinned JSON and history bundle available during the pilot. Use the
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
clear `CATALOG_SQLITE_PATH` and restart with the pinned JSON and history bundle.

### Example Usage

```elixir
# List all providers
LLMDb.provider()

# List all models
LLMDb.model()

# Find models with specific capabilities
LLMDb.model()
|> Enum.filter(fn model ->
  caps = model.capabilities || %{}
  caps[:chat] and get_in(caps, [:tools, :enabled])
end)
```

## Development

### Prerequisites

- Elixir 1.14+
- Erlang/OTP 25+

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

The application is configured for deployment to standard Phoenix hosting platforms.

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
