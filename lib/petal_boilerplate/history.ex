defmodule PetalBoilerplate.History do
  @moduledoc """
  Wrapper around `LLMDB.History` with app-level defaults and limit validation.
  """

  require Logger

  @default_timeline_limit 200
  @default_recent_limit 50
  @max_limit 500
  @history_archive_name "petal_boilerplate-llm_db-history.tar.gz"
  @history_staging_suffix "-staging"

  alias LLMDB.{History.Bundle, Snapshot.ReleaseStore}
  alias PetalBoilerplate.CatalogSQLite

  @doc """
  Configures a writable history directory and syncs the published bundle when needed.
  """
  def configure_runtime_bundle do
    history_dir = configure_runtime_directory()

    case ensure_local_bundle(history_dir) do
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
    Application.put_env(:llm_db, :history_dir, history_dir)

    case seed_bundled_history(history_dir) do
      :ok ->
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
    System.get_env("LLMDB_HISTORY_DIR") ||
      Path.join([System.tmp_dir!(), "petal_boilerplate", "llm_db", "history"])
  end

  @doc """
  Returns whether runtime history artifacts are available.
  """
  def available? do
    case CatalogSQLite.history_meta() do
      :disabled -> LLMDB.History.available?()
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
      :disabled -> LLMDB.History.meta()
      result -> result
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
          with {:ok, events, meta} <-
                 read_json_history(:timeline, :timeline_with_meta, [provider, model_id]) do
            {:ok, Enum.take(events, -normalized_limit), compact_meta(meta)}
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
        :disabled -> read_json_history(:recent, :recent_with_meta, [normalized_limit])
        result -> result
      end
      |> compact_history_result()
    end
  end

  defp read_json_history(query, query_with_meta, args) do
    if Code.ensure_loaded?(LLMDB.History) and
         function_exported?(LLMDB.History, query_with_meta, length(args)) do
      apply(LLMDB.History, query_with_meta, args)
    else
      with {:ok, events} <- apply(LLMDB.History, query, args),
           {:ok, meta} <- LLMDB.History.meta() do
        {:ok, events, meta}
      end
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
    ensure_req_started()

    case ReleaseStore.fetch_history_meta() do
      {:ok, %{"to_snapshot_id" => snapshot_id}} when is_binary(snapshot_id) ->
        if history_current?(history_dir, snapshot_id) do
          :ok
        else
          sync_history_bundle(history_dir)
        end

      {:ok, _meta} ->
        fall_back_to_local_bundle(history_dir, {:error, :not_found})

      {:error, _reason} = error ->
        fall_back_to_local_bundle(history_dir, error)
    end
  end

  defp fall_back_to_local_bundle(history_dir, error) do
    if history_available_locally?(history_dir), do: :ok, else: error
  end

  defp history_current?(history_dir, snapshot_id) do
    case Bundle.read_meta(history_dir) do
      {:ok, %{"to_snapshot_id" => ^snapshot_id}} -> true
      _ -> false
    end
  end

  defp history_available_locally?(history_dir) do
    match?({:ok, _meta}, Bundle.read_meta(history_dir))
  end

  defp seed_bundled_history(history_dir) do
    bundled_dir = bundled_history_dir()

    cond do
      bundled_dir == history_dir ->
        :ok

      history_available_locally?(history_dir) ->
        :ok

      is_binary(bundled_dir) and history_available_locally?(bundled_dir) ->
        copy_bundled_history(bundled_dir, history_dir)

      true ->
        :ok
    end
  end

  defp bundled_history_dir do
    Application.get_env(:petal_boilerplate, :bundled_history_dir) ||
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
           {:ok, _meta} <- Bundle.read_meta(staging_dir),
           {:ok, _files} <- File.rm_rf(history_dir),
           :ok <- File.rename(staging_dir, history_dir) do
        :ok
      end
    after
      File.rm_rf(staging_dir)
    end
  end

  defp sync_history_bundle(history_dir) do
    archive_path = Path.join(System.tmp_dir!(), @history_archive_name)
    staging_dir = history_dir <> @history_staging_suffix

    try do
      with :ok <- ReleaseStore.download_history_archive(archive_path),
           :ok <- replace_history_bundle(archive_path, history_dir, staging_dir) do
        :ok
      else
        error -> error
      end
    after
      File.rm(archive_path)
      File.rm_rf(staging_dir)
    end
  end

  defp replace_history_bundle(archive_path, history_dir, staging_dir) do
    backup_dir = history_dir <> "-previous"
    File.rm_rf(staging_dir)
    File.rm_rf(backup_dir)

    with :ok <- Bundle.install_archive(archive_path, staging_dir),
         {:ok, _meta} <- Bundle.read_meta(staging_dir) do
      swap_history_dir(staging_dir, history_dir, backup_dir)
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

  defp ensure_req_started do
    case Application.ensure_all_started(:req) do
      {:ok, _apps} -> :ok
      {:error, {:already_started, _app}} -> :ok
      {:error, reason} -> raise "failed to start req application: #{inspect(reason)}"
    end
  end
end
