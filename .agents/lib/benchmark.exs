# Times local catalog reads on fixed inputs: mix run .agents/lib/benchmark.exs OUT.json
# Initialization and warm reads are separate measurements. Nothing contacts the network.
alias PetalBoilerplate.{Catalog, CatalogArtifact}

[out] = System.argv()
warmup = String.to_integer(System.get_env("BENCH_WARMUP", "5"))
samples = String.to_integer(System.get_env("BENCH_SAMPLES", "50"))
filters = Catalog.parse_filters(%{"search" => "gpt", "caps" => "tools", "ctx" => "100000"})
sort = %{by: :newest, dir: :desc}
{provider, id} = {"openrouter", "openai/gpt-5.4"}

identity = fn
  models when is_list(models) ->
    ids = Enum.map(models, &"#{&1.provider}:#{&1.id}")

    %{
      count: length(ids),
      sha256: :crypto.hash(:sha256, Enum.join(ids, "\n")) |> Base.encode16(case: :lower)
    }

  {:ok, model, snapshot} ->
    "#{model.provider}:#{model.id}@#{snapshot}"

  {:error, reason} ->
    "error:#{inspect(reason)}"
end

measure = fn read ->
  Enum.each(1..warmup//1, fn _ -> read.() end)
  times = for _ <- 1..samples, do: elem(:timer.tc(read), 0)
  sorted = Enum.sort(times)

  %{
    median_us: Enum.at(sorted, div(samples, 2)),
    min_us: hd(sorted),
    max_us: List.last(sorted),
    result: identity.(read.())
  }
end

{init_us, :ok} = :timer.tc(fn -> :ok = CatalogArtifact.load() end)
{cache_us, _} = :timer.tc(&Catalog.refresh_cache/0)

result = %{
  warmup: warmup,
  samples: samples,
  snapshot_id: CatalogArtifact.revision().snapshot_id,
  initialization_us: %{catalog_load: init_us, cache_build: cache_us},
  filter:
    Map.put(
      measure.(fn -> Catalog.list_models(Catalog.list_all_models(), filters, sort) end),
      :input,
      "search=gpt caps=tools ctx>=100000 sort=newest"
    ),
  exact:
    Map.put(measure.(fn -> CatalogArtifact.exact(provider, id) end), :input, "#{provider}:#{id}"),
  miss:
    Map.put(
      measure.(fn -> CatalogArtifact.exact("openai", "no-such-model") end),
      :input,
      "openai:no-such-model"
    )
}

unless result.exact.result == "#{result.exact.input}@#{result.snapshot_id}" do
  raise "expected #{result.exact.input} in the active snapshot, got #{result.exact.result}"
end

unless result.miss.result == identity.({:error, :not_found}) do
  raise "expected a miss for #{result.miss.input}, got #{result.miss.result}"
end

File.write!(out, Jason.encode!(result, pretty: true))

for key <- [:filter, :exact, :miss],
    do:
      IO.puts(
        "#{key}: median #{result[key].median_us}us over #{samples} samples -> #{inspect(result[key].result)}"
      )
