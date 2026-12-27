# Kiln CI

The `Kiln / CI` commit status shows the result of a private Kiln job.
During the pilot, Kiln accepts non-forced pushes by the approved account
to `main` and `kiln/verify-ci`. The job checks the exact source commit.
Keep GitHub-hosted checks enabled for pull requests and forks.

Kiln checks the locked Hex release of LLMDB and a pinned source checkout.
Both runs use the system libvips library on Linux. The locked run also
checks the promotion script, WebMCP and static assets.

To repeat the checks in a clean checkout, first run the standard test lane.

```sh
export MIX_ENV=test VIX_COMPILATION_MODE=PLATFORM_PROVIDED_LIBVIPS
unset LLMDB_CHECKOUT
node --test .github/scripts/promotion.test.mjs
.agents/setup
.agents/verify
```

Then point `LLMDB_CHECKOUT` at a clean checkout of the LLMDB revision shown
in the Kiln job and run the integration lane.

```sh
export LLMDB_CHECKOUT="$(cd ../llmdb && pwd)"
.agents/setup --local-integration
mix compile --warnings-as-errors
mix test --seed 0
git diff --exit-code -- mix.lock
```

Keep the production promotion workflow and its required hosted checks in place.
