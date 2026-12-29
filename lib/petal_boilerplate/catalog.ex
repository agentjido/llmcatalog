defmodule PetalBoilerplate.Catalog do
  @moduledoc """
  Domain logic for querying, filtering, and sorting LLM models.

  This module encapsulates all the business logic for working with the llm_db
  model catalog, including enrichment for fast filtering and sorting operations.

  Models are stored in `:persistent_term` for shared read access, with ETS indexes
  for direct model lookups.
  """

  alias PetalBoilerplate.CatalogArtifact
  alias PetalBoilerplate.Catalog.Filters
  alias PetalBoilerplate.Catalog.Trending

  @ets_table :catalog_models
  @models_key {__MODULE__, :models}
  @model_count_key {__MODULE__, :model_count}
  @analytics_search_allowlist_key {__MODULE__, :analytics_search_allowlist}
  @default_page_size 50
  @size_sort_fields [
    :total_parameters,
    :active_parameters,
    :minimum_ram_gb,
    :minimum_vram_gb
  ]
  @trending_diversity_size 24
  @trending_models_per_author 2
  @external_rank_window 100
  @author_aliases %{
    "moonshot" => "moonshotai",
    "xai" => "x-ai",
    "zai" => "z-ai"
  }

  @capability_definitions [
    {:chat, [:chat], "Chat", "Supports conversational chat interactions"},
    {:evaluate, [:evaluate], "Evaluate", "Returns typed decisions for evaluation questions"},
    {:embeddings, [:embeddings], "Embed", "Can generate text embeddings for semantic search"},
    {:reasoning, [:reasoning, :enabled], "Reason",
     "Extended thinking and chain-of-thought reasoning"},
    {:tools, [:tools, :enabled], "Tools", "Can call external tools and functions"},
    {:tools_streaming, [:tools, :streaming], nil, nil},
    {:tools_strict, [:tools, :strict], nil, nil},
    {:tools_parallel, [:tools, :parallel], nil, nil},
    {:batch, [:batch, :supported], "Batch", "Supports provider batch or async batch APIs"},
    {:citations, [:citations, :supported], "Cite", "Can attach citations or source references"},
    {:code_execution, [:code_execution, :supported], "Code",
     "Supports provider-hosted code execution"},
    {:context_management, [:context_management, :supported], "Ctx Mgmt",
     "Supports provider context management controls"},
    {:json_native, [:json, :native], "JSON", "Native JSON output mode"},
    {:json_schema, [:json, :schema], nil, nil},
    {:json_strict, [:json, :strict], nil, nil},
    {:streaming_text, [:streaming, :text], "Stream", "Supports streaming text responses"},
    {:streaming_tool_calls, [:streaming, :tool_calls], nil, nil}
  ]

  @doc """
  Returns the list of capability definitions with their keys, paths, and labels.
  Used for consistent capability handling across enrichment and UI.
  """
  def capability_definitions, do: @capability_definitions

  @doc """
  Returns capabilities that have UI labels (for badges).
  Returns list of {key, path, label, tooltip} tuples.
  """
  def labeled_capabilities do
    @capability_definitions
    |> Enum.filter(fn {_key, _path, label, _tooltip} -> label != nil end)
    |> Enum.map(fn {key, path, label, tooltip} -> {key, path, label, tooltip} end)
  end

  @doc """
  Returns all providers from llm_db.
  """
  def list_providers do
    CatalogArtifact.providers()
  end

  @doc """
  Initializes the ETS cache for enriched models.
  Call this at application startup.
  """
  def init_cache do
    raw_models = CatalogArtifact.models()
    history_index = build_history_index()
    models = raw_models |> Enum.map(&enrich_model(&1, history_index))
    store_models(models)
    store_analytics_search_allowlist(models)
    :ok
  end

  @doc """
  Rebuilds the ETS cache using the current runtime configuration.
  """
  def refresh_cache do
    init_cache()
  end

  @doc """
  Finds a single model by provider and model_id.
  Used for direct lookups (e.g., for OG meta tags on initial page load).
  """
  def get_model(provider, model_id) do
    lookup_index({:provider_model, to_string(provider), model_id})
  end

  @doc """
  Finds a single model by its DOM id.
  """
  def get_model_by_dom_id(dom_id) do
    lookup_index({:dom_id, dom_id})
  end

  def find_model(provider, model_id) do
    get_model(provider, model_id)
  end

  @doc """
  Returns all models, enriched with computed fields for fast filtering.
  Uses `:persistent_term` if available, otherwise loads and caches.
  """
  def list_all_models do
    case :persistent_term.get(@models_key, :undefined) do
      :undefined ->
        init_cache()
        list_all_models()

      models ->
        maybe_attach_history_metadata(models)
    end
  end

  @doc """
  Returns the total number of models in the catalog.
  """
  def total_model_count do
    case :persistent_term.get(@model_count_key, :undefined) do
      :undefined ->
        init_cache()
        total_model_count()

      count ->
        count
    end
  end

  @doc """
  Returns a canonical analytics value only when a search exactly matches a
  catalog provider name or ID, model name, or model ID.

  Unrecognized search text is never returned.
  """
  def analytics_search_value(search) when is_binary(search) do
    case normalize_analytics_search(search) do
      "" -> "none"
      normalized -> Map.get(analytics_search_allowlist(), normalized, "other")
    end
  end

  @doc """
  Filters and sorts models based on the given filters and sort configuration.
  Accepts either a Filters struct or a map.
  """
  def list_models(all_models, %Filters{} = filters, sort) do
    list_models(all_models, Filters.to_filter_map(filters), sort)
  end

  def list_models(all_models, filters, sort) when is_map(filters) do
    all_models
    |> filter_models(filters)
    |> sort_models(sort)
  end

  @doc """
  Filters, sorts, and paginates models from the shared catalog in a single step.
  """
  def query_models(filters, sort, page, page_size \\ @default_page_size) do
    list_all_models()
    |> list_models(filters, sort)
    |> paginate(page, page_size)
  end

  @doc """
  Paginates a list of models.
  Returns {page_models, total_count, total_pages}.
  """
  def paginate(models, page, page_size \\ @default_page_size) do
    total = length(models)
    total_pages = max(1, ceil(total / page_size))
    page = max(1, min(page, total_pages))

    page_models =
      models
      |> Enum.drop((page - 1) * page_size)
      |> Enum.take(page_size)

    {page_models, total, total_pages, page}
  end

  @doc """
  Returns the default page size.
  """
  def default_page_size, do: @default_page_size

  @doc """
  Returns the default filter configuration as a Filters struct.
  """
  def default_filters do
    Filters.new()
  end

  @doc """
  Returns the default sort configuration.
  """
  def default_sort do
    %{by: :trending, dir: :desc}
  end

  @doc """
  Parses filter parameters from form input into a Filters struct.
  Delegates to Filters.from_params/1.
  """
  def parse_filters(params) do
    Filters.from_params(params)
  end

  @doc """
  Counts the number of active filters for display in the UI.
  Delegates to Filters.active_filter_count/1.
  """
  def active_filter_count(%Filters{} = filters) do
    Filters.active_filter_count(filters)
  end

  def active_filter_count(filters) when is_map(filters) do
    count = 0
    count = if filters.search != "", do: count + 1, else: count
    count = count + MapSet.size(filters.provider_ids)
    count = count + Enum.count(Map.values(filters.capabilities), & &1)
    count = count + MapSet.size(filters.modalities_in)
    count = count + MapSet.size(filters.modalities_out)
    count = if filters.min_context, do: count + 1, else: count
    count = if filters.min_output, do: count + 1, else: count
    count = if filters.max_cost_in, do: count + 1, else: count
    count = if filters.max_cost_out, do: count + 1, else: count
    count = if filters.show_deprecated, do: count + 1, else: count
    count = if not filters.allowed_only, do: count + 1, else: count
    count
  end

  @doc """
  Formats an integer with thousand separators.
  """
  def format_number(nil), do: "N/A"

  def format_number(num) when is_integer(num) do
    num
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/.{3}(?=.)/, "\\0,")
    |> String.reverse()
  end

  def format_number(num) when is_float(num) do
    :erlang.float_to_binary(num, decimals: 2)
  end

  @doc """
  Formats a dollar amount with at least two decimal places. Catalog rates can
  include fractions of a cent, even when the unit is a million tokens.
  """
  def format_cost(nil), do: "N/A"

  def format_cost(cost) when is_integer(cost), do: "$#{cost}.00"

  def format_cost(cost) when is_float(cost) do
    # Nine places cover catalog rates without exposing floating-point noise.
    # Keep smaller nonzero rates visible if the catalog adds them.
    case :erlang.float_to_binary(cost, [:compact, decimals: 9]) do
      zero when zero in ["0.0", "-0.0"] and cost != 0.0 ->
        "$#{cost}"

      price ->
        [dollars, fraction] = String.split(price, ".")
        "$#{dollars}.#{String.pad_trailing(fraction, 2, "0")}"
    end
  end

  # Private functions

  defp enrich_model(model, history_index) do
    aliases = Enum.join(model.aliases || [], " ")
    tags = Enum.join(model.tags || [], " ")

    caps = model.capabilities || %{}

    capability_terms =
      labeled_capabilities()
      |> Enum.filter(fn {_key, path, _label, _tooltip} -> get_capability(caps, path) end)
      |> Enum.map(fn {key, _path, _label, _tooltip} -> to_string(key) end)
      |> Enum.join(" ")

    search =
      [
        to_string(model.provider),
        model.id,
        model.name,
        model.family || "",
        aliases,
        tags,
        capability_terms
      ]
      |> Enum.filter(&is_binary/1)
      |> Enum.join(" ")
      |> String.downcase()

    caps_set =
      @capability_definitions
      |> Enum.reduce(MapSet.new(), fn {key, path, _label, _tooltip}, acc ->
        if get_capability(caps, path), do: MapSet.put(acc, key), else: acc
      end)

    modalities = model.modalities || %{}
    in_set = MapSet.new(modalities[:input] || [])
    out_set = MapSet.new(modalities[:output] || [])

    dom_id = "model-#{model.provider}-#{:erlang.phash2({model.provider, model.id})}"
    original_id = model.id
    history_summary = Map.get(history_index, history_key(model.provider, original_id), %{})
    llmfit = model |> Map.get(:extra) |> map_value(:llmfit)
    moe = map_value(llmfit, :moe)
    memory = map_value(llmfit, :memory)

    model
    |> Map.put(:id, dom_id)
    |> Map.put(:model_id, original_id)
    |> Map.put(:__search, search)
    |> Map.put(:__caps, caps_set)
    |> Map.put(:__in, in_set)
    |> Map.put(:__out, out_set)
    |> Map.put(:__context, get_in(model.limits, [:context]) || 0)
    |> Map.put(:__output, get_in(model.limits, [:output]) || 0)
    |> Map.put(:__cost_in, get_in(model.cost, [:input]))
    |> Map.put(:__cost_out, get_in(model.cost, [:output]))
    |> Map.put(:__architecture, architecture_type(llmfit))
    |> Map.put(:__total_parameters, numeric_metadata(llmfit, :parameters_raw))
    |> Map.put(:__active_parameters, numeric_metadata(moe, :active_parameters))
    |> Map.put(:__minimum_ram_gb, numeric_metadata(memory, :min_ram_gb))
    |> Map.put(:__minimum_vram_gb, numeric_metadata(memory, :min_vram_gb))
    |> Map.put(:__last_changed_at, Map.get(history_summary, :captured_at))
    |> Map.put(:__last_changed_epoch, Map.get(history_summary, :captured_at_epoch))
    |> Map.put(:__allowed?, true)
    |> Map.put(:__provider_str, to_string(model.provider))
  end

  defp maybe_attach_history_metadata([]), do: []

  defp maybe_attach_history_metadata(models) do
    if missing_history_metadata?(models) do
      case build_history_index() do
        history_index when map_size(history_index) > 0 ->
          refreshed_models =
            Enum.map(models, fn model ->
              model_id = Map.get(model, :model_id, Map.get(model, :id))
              history_summary = Map.get(history_index, history_key(model.provider, model_id), %{})

              model
              |> Map.put(:__last_changed_at, Map.get(history_summary, :captured_at))
              |> Map.put(:__last_changed_epoch, Map.get(history_summary, :captured_at_epoch))
            end)

          store_models(refreshed_models)
          refreshed_models

        _ ->
          models
      end
    else
      models
    end
  end

  defp missing_history_metadata?(models) do
    Enum.any?(models) and Enum.all?(models, &is_nil(Map.get(&1, :__last_changed_epoch)))
  end

  defp get_capability(caps, [root | _rest] = path) do
    value = get_nested(caps, path)

    if is_nil(value) and length(path) > 1 do
      caps
      |> map_value(root)
      |> fallback_capability_truthy?()
    else
      capability_truthy?(value)
    end
  end

  defp get_capability(_caps, []), do: false

  defp get_nested(value, []), do: value

  defp get_nested(value, [key | rest]) when is_map(value) do
    case map_value(value, key) do
      nil ->
        nil

      nested ->
        get_nested(nested, rest)
    end
  end

  defp get_nested(_value, _path), do: nil

  defp map_value(map, key) when is_map(map) and is_atom(key) do
    string_key = Atom.to_string(key)

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      Map.has_key?(map, string_key) -> Map.get(map, string_key)
      true -> nil
    end
  end

  defp map_value(map, key) when is_map(map) and is_binary(key) do
    Map.get(map, key)
  end

  defp map_value(_map, _key), do: nil

  defp capability_truthy?(nil), do: false
  defp capability_truthy?(false), do: false
  defp capability_truthy?(true), do: true

  defp capability_truthy?(%{} = capability) do
    cond do
      not is_nil(map_value(capability, :enabled)) ->
        capability_truthy?(map_value(capability, :enabled))

      not is_nil(map_value(capability, :supported)) ->
        capability_truthy?(map_value(capability, :supported))

      true ->
        map_size(capability) > 0
    end
  end

  defp capability_truthy?(value), do: value not in [nil, false]

  defp architecture_type(llmfit) when is_map(llmfit) do
    case llmfit |> map_value(:moe) |> map_value(:is_moe) do
      true -> :moe
      false -> :dense
      _ -> if usable_architecture?(llmfit), do: :dense, else: :unknown
    end
  end

  defp architecture_type(_llmfit), do: :unknown

  defp usable_architecture?(llmfit) do
    case map_value(llmfit, :architecture) do
      architecture when is_binary(architecture) -> String.trim(architecture) != ""
      _ -> false
    end
  end

  defp numeric_metadata(metadata, key) do
    case map_value(metadata, key) do
      value when is_number(value) -> value
      _ -> nil
    end
  end

  defp fallback_capability_truthy?(%{} = capability) do
    cond do
      not is_nil(map_value(capability, :enabled)) ->
        capability_truthy?(map_value(capability, :enabled))

      not is_nil(map_value(capability, :supported)) ->
        capability_truthy?(map_value(capability, :supported))

      true ->
        capability_truthy?(capability)
    end
  end

  defp fallback_capability_truthy?(value), do: capability_truthy?(value)

  defp filter_models(models, filters) do
    recent_change_cutoff = recent_change_cutoff_epoch(filters.changed_within_days)

    models
    |> Enum.filter(fn model ->
      passes_provider?(model, filters.provider_ids) and
        passes_search?(model, filters.search) and
        passes_deprecated?(model, filters.show_deprecated) and
        passes_allowed?(model, filters.allowed_only) and
        passes_capabilities?(model, filters.capabilities) and
        passes_modalities?(model, filters.modalities_in, filters.modalities_out) and
        passes_architecture?(model, Map.get(filters, :architecture, :all)) and
        passes_recent_change?(model, recent_change_cutoff) and
        passes_limits?(model, filters.min_context, filters.min_output) and
        passes_cost?(model, filters.max_cost_in, filters.max_cost_out)
    end)
  end

  defp passes_provider?(model, provider_ids) do
    MapSet.size(provider_ids) == 0 or MapSet.member?(provider_ids, model.__provider_str)
  end

  defp passes_search?(_model, ""), do: true

  defp passes_search?(%{__search: search_idx}, term) do
    String.contains?(search_idx, String.downcase(term))
  end

  defp passes_deprecated?(_model, true), do: true

  defp passes_deprecated?(model, false) do
    not (model.deprecated || Map.get(model, :deprecated?, false))
  end

  defp passes_allowed?(_model, false), do: true
  defp passes_allowed?(%{__allowed?: allowed?}, true), do: allowed?

  defp passes_capabilities?(%{__caps: caps_set}, filters) do
    required =
      filters
      |> Enum.filter(fn {_key, enabled} -> enabled end)
      |> Enum.map(fn {key, _} -> key end)

    Enum.all?(required, &MapSet.member?(caps_set, &1))
  end

  defp passes_modalities?(%{__in: in_set, __out: out_set}, in_filters, out_filters) do
    in_ok = MapSet.size(in_filters) == 0 or MapSet.subset?(in_filters, in_set)
    out_ok = MapSet.size(out_filters) == 0 or MapSet.subset?(out_filters, out_set)
    in_ok and out_ok
  end

  defp passes_architecture?(_model, :all), do: true

  defp passes_architecture?(model, architecture) do
    Map.get(model, :__architecture, :unknown) == architecture
  end

  defp passes_recent_change?(_model, nil), do: true

  defp passes_recent_change?(%{__last_changed_epoch: epoch}, cutoff_epoch)
       when is_integer(epoch) and is_integer(cutoff_epoch) do
    epoch >= cutoff_epoch
  end

  defp passes_recent_change?(_model, _cutoff_epoch), do: false

  defp passes_limits?(%{__context: ctx, __output: out}, min_context, min_output) do
    context_ok = is_nil(min_context) or (is_integer(ctx) and ctx >= min_context)
    output_ok = is_nil(min_output) or (is_integer(out) and out >= min_output)
    context_ok and output_ok
  end

  defp passes_cost?(%{__cost_in: cin, __cost_out: cout}, max_in, max_out) do
    in_ok = is_nil(max_in) or (is_number(cin) and cin <= max_in)
    out_ok = is_nil(max_out) or (is_number(cout) and cout <= max_out)
    in_ok and out_ok
  end

  defp sort_models(models, %{by: :recently_changed, dir: dir}) do
    Enum.sort(models, &compare_recently_changed(&1, &2, dir))
  end

  defp sort_models(models, %{by: :trending, dir: dir}) do
    snapshot = Trending.snapshot()

    {primary, duplicates} =
      models
      |> Enum.map(&trending_entry(&1, snapshot))
      |> Enum.group_by(& &1.canonical_id)
      |> Enum.map(fn {_canonical_id, entries} -> split_primary_route(entries) end)
      |> Enum.unzip()

    primary =
      primary
      |> Enum.sort_by(&trending_sort_key/1)
      |> diversify_trending_results()

    duplicates = duplicates |> List.flatten() |> Enum.sort_by(&trending_sort_key/1)
    sorted = Enum.map(primary ++ duplicates, & &1.model)
    if dir == :asc, do: Enum.reverse(sorted), else: sorted
  end

  defp sort_models(models, %{by: :popular, dir: dir}) do
    sort_external_rank(models, Trending.snapshot().popular, dir)
  end

  defp sort_models(models, %{by: :intelligence, dir: dir}) do
    sort_external_rank(models, Trending.snapshot().intelligence, dir)
  end

  defp sort_models(models, %{by: :newest, dir: dir}) do
    Enum.sort_by(models, &date_sort_key(&1, :release_date, dir))
  end

  defp sort_models(models, %{by: by, dir: dir}) when by in @size_sort_fields do
    Enum.sort_by(models, fn model ->
      case sort_value(model, by) do
        value when is_number(value) ->
          ordered_value = if dir == :asc, do: value, else: -value
          {0, ordered_value, recent_tie_breaker(model)}

        _ ->
          {1, 0, recent_tie_breaker(model)}
      end
    end)
  end

  defp sort_models(models, %{by: by, dir: dir}) do
    models
    |> Enum.sort_by(&sort_value(&1, by), sort_direction(dir))
  end

  defp sort_value(model, :provider), do: {model.provider, model.id}
  defp sort_value(model, :id), do: model.id
  defp sort_value(model, :name), do: model.name
  defp sort_value(model, :family), do: model.family || ""
  defp sort_value(model, :context), do: model.__context || 0
  defp sort_value(model, :output), do: model.__output || 0
  defp sort_value(model, :cost_in), do: model.__cost_in || 999_999
  defp sort_value(model, :cost_out), do: model.__cost_out || 999_999
  defp sort_value(model, :total_parameters), do: Map.get(model, :__total_parameters)
  defp sort_value(model, :active_parameters), do: Map.get(model, :__active_parameters)
  defp sort_value(model, :minimum_ram_gb), do: Map.get(model, :__minimum_ram_gb)
  defp sort_value(model, :minimum_vram_gb), do: Map.get(model, :__minimum_vram_gb)

  defp trending_entry(model, snapshot) do
    {canonical_id, popular_rank, intelligence_rank} = external_identity(model, snapshot)

    %{
      model: model,
      canonical_id: canonical_id,
      author: canonical_author(canonical_id),
      score:
        rank_score(popular_rank, 55.0) +
          release_score(model) +
          rank_score(intelligence_rank, 15.0),
      route_quality: route_quality(model, canonical_id)
    }
  end

  defp split_primary_route(entries) do
    [primary | duplicates] =
      Enum.sort_by(entries, fn entry ->
        {-entry.route_quality, recent_tie_breaker(entry.model)}
      end)

    {primary, duplicates}
  end

  defp trending_sort_key(entry) do
    {-entry.score, recent_tie_breaker(entry.model)}
  end

  defp diversify_trending_results(entries) do
    {head, tail} = take_diverse(entries, @trending_diversity_size, %{}, [])
    head ++ tail
  end

  defp take_diverse(entries, 0, _counts, selected), do: {Enum.reverse(selected), entries}
  defp take_diverse([], _remaining, _counts, selected), do: {Enum.reverse(selected), []}

  defp take_diverse(entries, remaining, counts, selected) do
    case Enum.split_while(entries, fn entry ->
           Map.get(counts, entry.author, 0) >= @trending_models_per_author
         end) do
      {_skipped, []} ->
        {Enum.reverse(selected), entries}

      {skipped, [entry | rest]} ->
        next_entries = skipped ++ rest
        next_counts = Map.update(counts, entry.author, 1, &(&1 + 1))
        take_diverse(next_entries, remaining - 1, next_counts, [entry | selected])
    end
  end

  defp sort_external_rank(models, ranks, dir) do
    Enum.sort_by(models, fn model ->
      {_canonical_id, rank} = match_external_rank(model, ranks)

      case rank do
        rank when is_integer(rank) ->
          ordered_rank = if dir == :asc, do: -rank, else: rank
          {0, ordered_rank, -release_epoch(model), recent_tie_breaker(model)}

        _ ->
          {1, 0, -release_epoch(model), recent_tie_breaker(model)}
      end
    end)
  end

  defp external_identity(model, snapshot) do
    {popular_id, popular_rank} = match_external_rank(model, snapshot.popular)
    {intelligence_id, intelligence_rank} = match_external_rank(model, snapshot.intelligence)
    canonical_id = popular_id || intelligence_id || fallback_canonical_id(model)
    {canonical_id, popular_rank, intelligence_rank}
  end

  defp match_external_rank(model, ranks) do
    model
    |> external_id_candidates()
    |> Enum.find_value({nil, nil}, fn candidate ->
      case Map.get(ranks, candidate) do
        rank when is_integer(rank) -> {candidate, rank}
        _ -> nil
      end
    end)
  end

  defp external_id_candidates(model) do
    model_id = Map.get(model, :model_id, model.id)
    model_name = Map.get(model, :model)
    provider = normalized_author(Map.get(model, :__provider_str, to_string(model.provider)))
    bare_id = model_id |> String.split("/") |> List.last()

    [model_id, model_name, "#{provider}/#{bare_id}"]
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  defp fallback_canonical_id(model) do
    model_id = Map.get(model, :model_id, model.id)

    if String.contains?(model_id, "/") do
      model_id
    else
      provider = normalized_author(Map.get(model, :__provider_str, to_string(model.provider)))
      "#{provider}/#{model_id}"
    end
  end

  defp canonical_author(canonical_id) do
    canonical_id |> String.split("/", parts: 2) |> List.first()
  end

  defp normalized_author(author) do
    author = author |> to_string() |> String.replace("_", "-")
    Map.get(@author_aliases, author, author)
  end

  defp route_quality(model, canonical_id) do
    provider = normalized_author(Map.get(model, :__provider_str, to_string(model.provider)))
    first_party = if provider == canonical_author(canonical_id), do: 100, else: 0
    executable = if Map.get(model, :catalog_only, false), do: 0, else: 10
    named = if is_binary(Map.get(model, :name)), do: 1, else: 0
    first_party + executable + named
  end

  defp rank_score(rank, weight) when is_integer(rank) and rank <= @external_rank_window do
    weight * (1.0 - (rank - 1) / @external_rank_window)
  end

  defp rank_score(_rank, _weight), do: 0.0

  defp release_score(model) do
    case date_to_epoch(Map.get(model, :release_date)) do
      epoch when is_integer(epoch) ->
        age_days =
          max(0.0, (DateTime.utc_now() |> DateTime.to_unix() |> Kernel.-(epoch)) / 86_400)

        30.0 * :math.exp(-age_days / 30.0)

      _ ->
        0.0
    end
  end

  defp date_sort_key(model, field, dir) do
    case date_to_epoch(Map.get(model, field)) do
      epoch when is_integer(epoch) ->
        ordered_epoch = if dir == :asc, do: epoch, else: -epoch
        {0, ordered_epoch, recent_tie_breaker(model)}

      _ ->
        {1, 0, recent_tie_breaker(model)}
    end
  end

  defp release_epoch(model), do: date_to_epoch(Map.get(model, :release_date)) || 0

  defp date_to_epoch(value) when is_binary(value) do
    with {:ok, date} <- Date.from_iso8601(String.slice(value, 0, 10)),
         {:ok, datetime} <- DateTime.new(date, ~T[00:00:00], "Etc/UTC") do
      DateTime.to_unix(datetime)
    else
      _ -> nil
    end
  end

  defp date_to_epoch(_value), do: nil

  defp compare_recently_changed(a, b, dir) do
    a_epoch = Map.get(a, :__last_changed_epoch)
    b_epoch = Map.get(b, :__last_changed_epoch)

    cond do
      is_integer(a_epoch) and is_integer(b_epoch) and a_epoch != b_epoch ->
        if dir == :asc, do: a_epoch <= b_epoch, else: a_epoch >= b_epoch

      is_integer(a_epoch) ->
        true

      is_integer(b_epoch) ->
        false

      true ->
        recent_tie_breaker(a) <= recent_tie_breaker(b)
    end
  end

  defp recent_tie_breaker(model) do
    {Map.get(model, :__provider_str, ""), Map.get(model, :model_id, model.id)}
  end

  defp recent_change_cutoff_epoch(nil), do: nil

  defp recent_change_cutoff_epoch(days) when is_integer(days) and days > 0 do
    DateTime.utc_now()
    |> DateTime.add(-days * 86_400, :second)
    |> DateTime.to_unix()
  end

  defp build_history_index do
    history = history_module()

    case history.recent(500) do
      {:ok, events} ->
        Enum.reduce(events, %{}, fn event, acc ->
          model_key = map_get(event, "model_key", :model_key)
          captured_at = map_get(event, "captured_at", :captured_at)

          cond do
            not is_binary(model_key) or not is_binary(captured_at) ->
              acc

            Map.has_key?(acc, model_key) ->
              acc

            true ->
              Map.put(acc, model_key, %{
                captured_at: captured_at,
                captured_at_epoch: iso8601_to_unix(captured_at)
              })
          end
        end)

      _ ->
        %{}
    end
  end

  defp history_module do
    Application.get_env(:petal_boilerplate, :history_module, PetalBoilerplate.History)
  end

  defp store_models(models) do
    ensure_lookup_table!()
    :persistent_term.put(@models_key, models)
    :persistent_term.put(@model_count_key, length(models))
    rebuild_lookup_indexes(models)
    :ok
  end

  defp analytics_search_allowlist do
    case :persistent_term.get(@analytics_search_allowlist_key, :undefined) do
      :undefined ->
        models = list_all_models()
        store_analytics_search_allowlist(models)
        :persistent_term.get(@analytics_search_allowlist_key)

      allowlist ->
        allowlist
    end
  end

  defp store_analytics_search_allowlist(models) do
    model_entries =
      Enum.reduce(models, %{}, fn model, entries ->
        entries
        |> put_analytics_search_entry(model.name, "model:#{model.name}")
        |> put_analytics_search_entry(model.model_id, "model:#{model.name}")
      end)

    allowlist =
      Enum.reduce(list_providers(), model_entries, fn provider, entries ->
        entries
        |> put_analytics_search_entry(provider.name, "provider:#{provider.name}")
        |> put_analytics_search_entry(to_string(provider.id), "provider:#{provider.name}")
      end)

    :persistent_term.put(@analytics_search_allowlist_key, allowlist)
  end

  defp put_analytics_search_entry(entries, value, canonical)
       when is_binary(value) and value != "" do
    Map.put(entries, normalize_analytics_search(value), canonical)
  end

  defp put_analytics_search_entry(entries, _value, _canonical), do: entries

  defp normalize_analytics_search(search) do
    search
    |> String.trim()
    |> String.replace(~r/\s+/u, " ")
    |> String.downcase()
  end

  defp rebuild_lookup_indexes(models) do
    :ets.delete_all_objects(@ets_table)

    lookup_entries =
      Enum.flat_map(models, fn model ->
        provider = Map.get(model, :__provider_str, to_string(model.provider))

        [
          {{:provider_model, provider, model.model_id}, model},
          {{:dom_id, model.id}, model}
        ]
      end)

    :ets.insert(@ets_table, lookup_entries)
    :ok
  end

  defp ensure_lookup_table! do
    if :ets.whereis(@ets_table) == :undefined do
      :ets.new(@ets_table, [:named_table, :set, :public, read_concurrency: true])
    end
  end

  defp lookup_index(key), do: lookup_index(key, false)

  defp lookup_index(key, rebuilt?) do
    ensure_lookup_table!()

    case :ets.lookup(@ets_table, key) do
      [{^key, model}] ->
        model

      [] ->
        case :persistent_term.get(@models_key, :undefined) do
          :undefined ->
            init_cache()
            lookup_index(key, true)

          _models when rebuilt? ->
            nil

          models ->
            # Only a table recreated after its owner exited is empty; a miss in a
            # populated table is an unknown model.
            if :ets.info(@ets_table, :size) == 0 do
              rebuild_lookup_indexes(models)
              lookup_index(key, true)
            end
        end
    end
  end

  defp history_key(provider, model_id), do: to_string(provider) <> ":" <> model_id

  defp iso8601_to_unix(timestamp) when is_binary(timestamp) do
    case DateTime.from_iso8601(timestamp) do
      {:ok, datetime, _offset} -> DateTime.to_unix(datetime)
      _ -> nil
    end
  end

  defp map_get(map, string_key, atom_key) when is_map(map) do
    Map.get(map, string_key) || Map.get(map, atom_key)
  end

  defp sort_direction(:asc), do: :asc
  defp sort_direction(:desc), do: :desc
end
