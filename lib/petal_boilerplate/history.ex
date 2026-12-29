defmodule PetalBoilerplate.History do
  @moduledoc """
  Reads published history with app-level defaults and limit validation.
  """

  require Logger

  @default_timeline_limit 200
  @default_recent_limit 50
  @max_limit 500
  @history_staging_suffix "-staging"

  alias PetalBoilerplate.{CatalogSQLite, HistoryArtifact, RuntimeConfig}

  @doc """
  Configures a writable history directory and syncs the published bundle when needed.
  """
  def configure_runtime_bundle do
    result =
      :global.trans(
        {{__MODULE__, :sync}, self()},
        fn ->
          dir = history_dir()

          unless match?({:ok, _}, HistoryArtifact.current(dir)),
            do: configure_runtime_directory()

          ensure_local_bundle(dir)
        end,
        [node()]
      )

    case result do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning("llm_db history bundle unavailable: #{inspect(reason)}")
        {:error, reason}
    end
  end

  @doc """
  Configures the writable history directory without performing network access.
  """
  def configure_runtime_directory do
    history_dir = history_dir()

    case load_local_history(history_dir) do
      {:ok, history} ->
        HistoryArtifact.activate(history_dir, history)

      {:error, :enoent} ->
        :ok

      error ->
        Logger.warning("failed to seed bundled llm_db history: #{inspect(error)}")
    end

    history_dir
  end

  @doc """
  Returns the configured local history directory.
  """
  def history_dir do
    RuntimeConfig.get(:history_dir) || System.get_env("LLMDB_HISTORY_DIR") ||
      Path.join([System.tmp_dir!(), "petal_boilerplate", "llm_db", "history"])
  end

  @doc """
  Returns whether runtime history artifacts are available.
  """
  def available? do
    case CatalogSQLite.history_meta() do
      :disabled -> match?({:ok, _}, HistoryArtifact.current(history_dir()))
      {:ok, _meta} -> true
      {:error, _reason} -> false
    end
  end

  @doc """
  Returns compact history metadata for API/UI consumers.
  """
  def meta do
    with {:ok, meta} <- history_meta() do
      {:ok, compact_meta(meta)}
    end
  end

  defp history_meta do
    case CatalogSQLite.history_meta() do
      :disabled ->
        with {:ok, history} <- HistoryArtifact.current(history_dir()), do: {:ok, history.meta}

      result ->
        result
    end
  end

  @doc """
  Returns model timeline events with a validated limit.
  """
  def timeline(provider, model_id, limit \\ @default_timeline_limit) when is_binary(model_id) do
    with {:ok, events, _meta} <- timeline_with_meta(provider, model_id, limit) do
      {:ok, events}
    end
  end

  @doc """
  Returns model timeline events and metadata from one history generation.
  """
  def timeline_with_meta(provider, model_id, limit) when is_binary(model_id) do
    with {:ok, normalized_limit} <- normalize_limit(limit),
         {:ok, normalized_provider} <- normalize_provider(provider) do
      case CatalogSQLite.timeline(normalized_provider, model_id, normalized_limit) do
        :disabled ->
          with {:ok, history} <- HistoryArtifact.current(history_dir()) do
            key = normalized_provider <> ":" <> model_id
            lineage = Map.get(history.lineage, key, key)
            events = Map.get(history.timelines, lineage, [])

            {:ok, HistoryArtifact.take_events(events, -normalized_limit),
             compact_meta(history.meta)}
          end

        result ->
          compact_history_result(result)
      end
    end
  end

  @doc """
  Returns recent events with a validated limit.
  """
  def recent(limit \\ @default_recent_limit) do
    with {:ok, events, _meta} <- recent_with_meta(limit) do
      {:ok, events}
    end
  end

  @doc """
  Returns recent events and metadata from one history generation.
  """
  def recent_with_meta(limit) do
    with {:ok, normalized_limit} <- normalize_limit(limit) do
      case CatalogSQLite.recent(normalized_limit) do
        :disabled ->
          with {:ok, history} <- HistoryArtifact.current(history_dir()) do
            {:ok, HistoryArtifact.take_events(history.recent, normalized_limit), history.meta}
          end

        result ->
          result
      end
      |> compact_history_result()
    end
  end

  defp compact_history_result({:ok, events, meta}), do: {:ok, events, compact_meta(meta)}
  defp compact_history_result({:error, _reason} = error), do: error

  defp normalize_provider(provider) when is_atom(provider), do: {:ok, Atom.to_string(provider)}

  defp normalize_provider(provider) when is_binary(provider) do
    case String.trim(provider) do
      "" -> {:error, :bad_provider}
      trimmed -> {:ok, trimmed}
    end
  end

  defp normalize_provider(_provider), do: {:error, :bad_provider}

  defp compact_meta(meta) do
    from_commit = map_get(meta, "from_commit", :from_commit)
    to_commit = map_get(meta, "to_commit", :to_commit)
    from_snapshot_id = map_get(meta, "from_snapshot_id", :from_snapshot_id)
    to_snapshot_id = map_get(meta, "to_snapshot_id", :to_snapshot_id)

    {range_kind, from_ref, to_ref} =
      cond do
        is_binary(from_snapshot_id) and is_binary(to_snapshot_id) ->
          {"snapshots", from_snapshot_id, to_snapshot_id}

        is_binary(from_commit) and is_binary(to_commit) ->
          {"commits", from_commit, to_commit}

        true ->
          {nil, nil, nil}
      end

    %{
      "from_commit" => map_get(meta, "from_commit", :from_commit),
      "to_commit" => map_get(meta, "to_commit", :to_commit),
      "from_snapshot_id" => from_snapshot_id,
      "to_snapshot_id" => to_snapshot_id,
      "from_ref" => from_ref,
      "to_ref" => to_ref,
      "range_kind" => range_kind,
      "generated_at" => map_get(meta, "generated_at", :generated_at),
      "snapshots_written" => map_get(meta, "snapshots_written", :snapshots_written),
      "unique_snapshots_written" =>
        map_get(meta, "unique_snapshots_written", :unique_snapshots_written),
      "events_written" => map_get(meta, "events_written", :events_written)
    }
  end

  defp normalize_limit(limit) when is_integer(limit) and limit > 0 do
    {:ok, min(limit, @max_limit)}
  end

  defp normalize_limit(limit) when is_binary(limit) do
    limit
    |> String.trim()
    |> parse_limit()
  end

  defp normalize_limit(_), do: {:error, :invalid_limit}

  defp parse_limit(""), do: {:error, :invalid_limit}

  defp parse_limit(limit) do
    case Integer.parse(limit) do
      {parsed, ""} -> normalize_limit(parsed)
      _ -> {:error, :invalid_limit}
    end
  end

  defp map_get(map, string_key, atom_key) do
    Map.get(map, string_key) || Map.get(map, atom_key)
  end

  defp ensure_local_bundle(history_dir) do
    case HistoryArtifact.latest() do
      {:ok, {%{"to_snapshot_id" => snapshot_id}, _url} = release} ->
        if history_current?(history_dir, snapshot_id) do
          :ok
        else
          sync_history_bundle(history_dir, release)
        end

      {:error, _reason} = error ->
        if match?({:ok, _}, HistoryArtifact.current(history_dir)), do: :ok, else: error
    end
  end

  defp history_current?(history_dir, snapshot_id) do
    match?(
      {:ok, %{meta: %{"to_snapshot_id" => ^snapshot_id}}},
      HistoryArtifact.current(history_dir)
    )
  end

  defp load_local_history(history_dir) do
    bundled_dir = bundled_history_dir()

    if is_binary(bundled_dir) and bundled_dir != history_dir and
         not File.regular?(Path.join(history_dir, "meta.json")) and
         File.regular?(Path.join(bundled_dir, "meta.json")) do
      copy_bundled_history(bundled_dir, history_dir)
    else
      HistoryArtifact.read(history_dir)
    end
  end

  defp bundled_history_dir do
    RuntimeConfig.get(:bundled_history_dir) ||
      case :code.priv_dir(:petal_boilerplate) do
        path when is_list(path) -> Path.join([List.to_string(path), "llm_db", "history"])
        _error -> nil
      end
  end

  defp copy_bundled_history(bundled_dir, history_dir) do
    staging_dir = history_dir <> @history_staging_suffix
    File.rm_rf(staging_dir)

    try do
      with :ok <- File.mkdir_p(Path.dirname(history_dir)),
           {:ok, _files} <- File.cp_r(bundled_dir, staging_dir),
           {:ok, history} <- HistoryArtifact.read(staging_dir),
           {:ok, _files} <- File.rm_rf(history_dir),
           :ok <- File.rename(staging_dir, history_dir) do
        {:ok, history}
      end
    after
      File.rm_rf(staging_dir)
    end
  end

  defp sync_history_bundle(history_dir, release) do
    staging_dir = history_dir <> @history_staging_suffix
    backup_dir = history_dir <> "-previous"
    File.rm_rf(staging_dir)
    File.rm_rf(backup_dir)

    try do
      with {:ok, history} <- HistoryArtifact.stage(release, staging_dir),
           :ok <- swap_history_dir(staging_dir, history_dir, backup_dir) do
        HistoryArtifact.activate(history_dir, history)
      end
    after
      File.rm_rf(staging_dir)
    end
  end

  defp swap_history_dir(staging_dir, history_dir, backup_dir) do
    if File.exists?(history_dir) do
      with :ok <- File.rename(history_dir, backup_dir) do
        case File.rename(staging_dir, history_dir) do
          :ok ->
            File.rm_rf(backup_dir)
            :ok

          {:error, reason} = error ->
            _ = File.rename(backup_dir, history_dir)

            Logger.warning(
              "Failed to promote history bundle (#{inspect(reason)}); restored previous"
            )

            error
        end
      end
    else
      File.rename(staging_dir, history_dir)
    end
  end
end
