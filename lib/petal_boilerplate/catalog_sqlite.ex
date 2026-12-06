defmodule PetalBoilerplate.CatalogSQLite do
  @moduledoc false

  use GenServer

  require Logger

  alias Exqlite.Sqlite3

  @application_id 0x4C4C4D44
  @schema_version 1
  @exact "SELECT body FROM offers WHERE provider = ? AND id = ?"
  @recent "SELECT body FROM events ORDER BY captured_at DESC, id DESC LIMIT ?"
  @timeline """
  SELECT body FROM events
  WHERE lineage_key = COALESCE(
    (SELECT lineage_key FROM lineage WHERE provider = ? AND id = ?), ?)
  ORDER BY captured_at DESC, id DESC LIMIT ?
  """

  def start_link(config), do: GenServer.start_link(__MODULE__, config, name: __MODULE__)

  def activate(path, manifest_path, mode) when mode in [:history, :history_and_exact] do
    with {:ok, generation} <- open_verified(path, manifest_path, mode) do
      GenServer.call(__MODULE__, {:activate, generation})
    end
  end

  def rollback, do: GenServer.call(__MODULE__, :rollback)

  def exact(provider, id), do: query({:exact, provider, id})
  def recent(limit), do: query({:recent, limit})
  def timeline(provider, id, limit), do: query({:timeline, provider, id, limit})
  def history_meta, do: query(:history_meta)

  defp query(request) do
    case Process.whereis(__MODULE__) do
      nil -> :disabled
      pid -> GenServer.call(pid, request)
    end
  end

  @impl true
  def init(nil), do: {:ok, {nil, nil}}

  def init({path, manifest_path, mode}) do
    case open_verified(path, manifest_path, mode) do
      {:ok, generation} ->
        {:ok, {generation, nil}}

      {:error, reason} ->
        Logger.warning("Could not activate SQLite catalog: #{inspect(reason)}")
        {:ok, {nil, nil}}
    end
  end

  @impl true
  def handle_call({:activate, generation}, _from, {current, previous}) do
    close(previous)
    {:reply, :ok, {generation, current}}
  end

  def handle_call(:rollback, _from, {_current, :rolled_back} = state), do: {:reply, :ok, state}

  def handle_call(:rollback, _from, {current, previous}) do
    close(current)
    {:reply, :ok, {previous, :rolled_back}}
  end

  def handle_call(_query, _from, {nil, _previous} = state), do: {:reply, :disabled, state}

  def handle_call(
        {:exact, provider, id},
        _from,
        {%{mode: :history_and_exact} = active, _} = state
      ) do
    result =
      case json_rows(active.db, @exact, [provider, id]) do
        {:ok, [model]} -> {:ok, model, active.snapshot_id}
        {:ok, []} -> {:error, :not_found}
        {:error, _reason} = error -> error
      end

    {:reply, result, state}
  end

  def handle_call({:exact, _provider, _id}, _from, state), do: {:reply, :disabled, state}

  def handle_call({:recent, limit}, _from, {active, _} = state) do
    {:reply, history_result(active, @recent, [limit]), state}
  end

  def handle_call({:timeline, provider, id, limit}, _from, {active, _} = state) do
    result =
      with {:ok, events, meta} <-
             history_result(active, @timeline, [provider, id, "#{provider}:#{id}", limit]) do
        {:ok, Enum.reverse(events), meta}
      end

    {:reply, result, state}
  end

  def handle_call(:history_meta, _from, {active, _} = state),
    do: {:reply, {:ok, active.history_meta}, state}

  defp history_result(active, query, params) do
    with {:ok, rows} <- json_rows(active.db, query, params), do: {:ok, rows, active.history_meta}
  end

  @doc false
  def open_verified(path, manifest_path, mode, open \\ &Sqlite3.open/2) do
    with {:ok, content} <- File.read(manifest_path),
         {:ok, manifest} <- Jason.decode(content),
         {:ok, identity} <- verify_file(path, manifest),
         {:ok, db} <- open.(path, mode: :readonly) do
      result =
        with :ok <- check_identity(path, identity),
             {:ok, generation} <- inspect_generation(db, manifest, mode),
             :ok <- check_identity(path, identity) do
          {:ok, generation}
        end

      case result do
        {:ok, _generation} = result ->
          result

        {:error, _reason} = error ->
          Sqlite3.close(db)
          error
      end
    end
  end

  defp verify_file(path, %{"schema_version" => @schema_version, "bytes" => bytes, "sha256" => sha}) do
    with {:ok, {^bytes, _, _, _, _, _} = identity} <- file_identity(path),
         {:ok, ^sha} <- file_digest(path),
         :ok <- check_identity(path, identity) do
      {:ok, identity}
    else
      _error -> {:error, :catalog_digest_mismatch}
    end
  end

  defp verify_file(_path, _manifest), do: {:error, :invalid_catalog_manifest}

  defp check_identity(path, expected) do
    case file_identity(path) do
      {:ok, ^expected} -> :ok
      _changed -> {:error, :catalog_file_changed}
    end
  end

  defp file_identity(path) do
    case File.stat(path, time: :posix) do
      {:ok, %{type: :regular} = stat} ->
        {:ok,
         {stat.size, stat.major_device, stat.minor_device, stat.inode, stat.ctime, stat.mtime}}

      {:ok, _stat} ->
        {:error, :invalid_catalog_file}

      {:error, _reason} = error ->
        error
    end
  end

  defp file_digest(path) do
    hash =
      Enum.reduce(
        File.stream!(path, 65_536),
        :crypto.hash_init(:sha256),
        &:crypto.hash_update(&2, &1)
      )

    {:ok, hash |> :crypto.hash_final() |> Base.encode16(case: :lower)}
  rescue
    error in File.Error -> {:error, error.reason}
  end

  defp inspect_generation(db, manifest, mode) do
    expected_snapshot = manifest["snapshot_id"]
    expected_history = manifest["history_id"]

    with {:ok, [[@application_id]]} <- rows(db, "PRAGMA application_id"),
         {:ok, [[@schema_version]]} <- rows(db, "PRAGMA user_version"),
         %{meta: %{source_snapshot_id: ^expected_snapshot}} <- LLMDB.snapshot(),
         {:ok, [[@schema_version, ^expected_snapshot, ^expected_history, raw_meta]]} <-
           rows(db, "SELECT schema_version, snapshot_id, history_id, history_meta FROM catalog"),
         {:ok, %{"to_snapshot_id" => ^expected_snapshot} = meta} <- Jason.decode(raw_meta),
         {:ok, [["ok"]]} <- rows(db, "PRAGMA quick_check") do
      {:ok, %{db: db, history_meta: meta, snapshot_id: expected_snapshot, mode: mode}}
    else
      _error -> {:error, :catalog_identity_mismatch}
    end
  end

  defp rows(db, sql, params \\ []) do
    with {:ok, statement} <- Sqlite3.prepare(db, sql) do
      try do
        with :ok <- Sqlite3.bind(statement, params), do: Sqlite3.fetch_all(db, statement)
      after
        Sqlite3.release(db, statement)
      end
    end
  end

  defp json_rows(db, sql, params) do
    with {:ok, rows} <- rows(db, sql, params) do
      {:ok, Enum.map(rows, fn [body] -> Jason.decode!(body) end)}
    end
  end

  defp close(nil), do: :ok
  defp close(:rolled_back), do: :ok
  defp close(%{db: db}), do: Sqlite3.close(db)
end
