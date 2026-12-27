# AGENTS.md

## Commands

### Build & Run
- **Dev server**: `mix phx.server` (or `iex -S mix phx.server` for interactive)
- **Setup**: `mix setup` (deps and assets; there is no database)
- **Assets**: `mix assets.build` (Tailwind + esbuild)

### Testing
- **All tests**: `mix test`
- **Single test file**: `mix test path/to/test_file.exs`
- **Single test**: `mix test path/to/test_file.exs:123` (with line number)
- **Watch mode**: `mix test.watch` (requires inotify-tools or similar)

### Code Quality
- **Format**: `mix format`
- **Check format**: `mix format --check-formatted`

### Agent scripts

Run these from the repository root. They need Elixir/OTP (a CI lane: 1.18/OTP 27 or
1.20.5/OTP 29.2.1), Node, pkg-config and libvips. They use `MIX_ENV=test` and the CI
libvips mode, never call Fly, secrets or the public site, and keep tracked files intact.

- `.agents/setup` fetches locked deps (`mix deps.get --check-locked`), compiles, installs
  the Tailwind and esbuild binaries and loads the packaged LLMDB catalog. It needs network
  access to hex.pm, GitHub and the asset tool downloads, and writes only `deps/`, `_build/`,
  `~/.mix` archives and `.agents/runs/`. A second run reuses valid work.
- `.agents/resume` reports tools or inputs (lockfile, mix.exs, `.tool-versions`, LLMDB
  source) that changed since setup. `.agents/preflight` reports missing prerequisites with
  the exact recovery command. Neither installs anything.
- `.agents/verify` runs the Phoenix CI steps offline: format check, compile with warnings as
  errors, the WebMCP node test, `mix test` and `mix assets.build`. `--quick` runs the catalog
  artifact, exact model API and history smoke tests. Both record the loaded snapshot ID and
  whether history was available. History uses fixtures and an empty per-run directory.
- `.agents/benchmark` times catalog initialization, then warm filtering, an exact lookup and
  a miss on fixed inputs (`BENCH_WARMUP`, `BENCH_SAMPLES`).
- `.agents/summarize [--json] <run-dir>` reads a saved run without starting Mix. It prints
  the verdict and first failure, or the v1 summary: schema version, SHA, dirty state,
  lockfile digest, tools, scope, catalog identity and each step's command, status, exit
  code, duration, test counts and relative log path.

Each run writes an ignored `.agents/runs/<run>/` directory. Commands exit with the first
failing step's exit code. If a test command exits 0, the script still fails (exit 1)
when no tests ran or the summary reports failures. It reports an incomplete run
(exit 3) when it cannot read a test count.
Interrupted runs exit 130. `summarize` exits 0 for a current pass, 1 failed, 3 incomplete
and 4 stale if the site, lockfile, data source or local LLMDB checkout changed. A run
whose commit, lockfile or worktree digest could not be computed is never a pass.

The locked Hex release is the default catalog. To test a local LLMDB checkout, set
`LLMDB_CHECKOUT` to a Git checkout and pass `--local-integration` to setup and verify.
Setup copies the release pins into `_build/llmdb-checkout.lock` and resolves extra
checkout dependencies there. Keep the same variable for resume and summarize. The
report records the local revision, worktree digest and checkout lock digest. Unset
`LLMDB_CHECKOUT` and run setup again for locked Hex release evidence.

```sh
.agents/setup && .agents/verify --quick && .agents/summarize --json "$(ls -d .agents/runs/*-quick-* | tail -1)"
```

CI checks both Elixir/OTP lanes. Fly builds the release image separately.
A merge to `main` does not deploy. Production runs only on a manual dispatch of
`fly-prod.yml`. Obtain production approval for the full main SHA before dispatch.
Pass that SHA as the `sha` input. Both Phoenix checks must pass on the main push.
Do not rerun a deployment. Test the gate without Fly with
`node --test .github/scripts/promotion.test.mjs`. Follow the
[deployment and recovery plan](DEPLOYMENT.md) before dispatching.
Run the script tests with `node --test .agents/test/*.test.mjs`.

## Architecture

**Type**: Phoenix 1.7 LiveView web app showcasing the `llm_db` Elixir package.

**Key modules**:
- `PetalBoilerplate.Catalog` - Domain logic: model filtering, sorting, pagination, ETS caching
- `PetalBoilerplate.Application` - OTP supervision tree
- `PetalBoilerplateWeb.Router` - Routes: `/` (model list), `/models/:provider/:id` (detail), `/about`, `/api/mcp` (POST)
- `PetalBoilerplateWeb.Live.ModelLive` - Phoenix LiveView component for browsing/filtering models
- `PetalBoilerplateWeb.Components.*` - Reusable UI components (Petal Components framework)

**Data flow**: `LLMDB` module → `Catalog.list_all_models()` (with ETS cache) → `ModelLive` (filtering/sorting/pagination) → HTML/Heex templates

**Storage**: No database (pure LLM model catalog data from `llm_db` package).

## Code Style

**Language**: Elixir 1.14+

**Formatting**: Phoenix conventions (via `.formatter.exs`):
- Module exports in `uses/1` and documentation
- Route macros without parens: `get "/path", MyController, :action`
- Slots/attrs without parens in components
- 2-space indentation, trailing commas in multi-line lists

**Imports**:
- `alias ModuleName` for references; `import` rarely used
- Qualified calls preferred: `Enum.map()` over `import Enum`

**Naming**:
- Modules: PascalCase; functions: snake_case
- Private functions: `defp` prefix with `_` for internal helpers
- Test modules: `*Test` suffix in `test/` directory

**Error handling**:
- Functions return `{:ok, data}` / `{:error, reason}` or raise on exceptional failures
- LiveView uses `handle_info` for async updates
- Catalog functions don't validate; assume llm_db data is valid

**Types & Patterns**:
- Use maps for flexible data structures (filters, params)
- MapSet for fast membership tests (provider IDs, modalities, capabilities)
- Pattern matching preferred in function heads (not guards when avoidable)

**Special notes**:
- Atom exhaustion: providers/modalities use strings not atoms (see `parse_provider_ids`)
- ETS caching: Catalog pre-enriches models (search indexes, capability sets) into `:catalog_models` table
- LiveView lifecycle: use `mount/3`, `handle_event/3`, `handle_info/2` patterns

## Release Hygiene

- Do not modify `CHANGELOG.md`; release notes are generated from Git history during release, so keep changes focused on proper Conventional Commits.
