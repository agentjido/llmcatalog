defmodule PetalBoilerplate.HistoryArtifact do
  @moduledoc false

  @api "https://api.github.com/repos/agentjido/llmdb/releases"
  @tag "history-latest"

  alias PetalBoilerplate.RuntimeConfig

  # Keyed by directory, so a history activated for one directory never
  # replaces the history of another.
  def current(dir) do
    case :persistent_term.get({__MODULE__, :history, dir}, nil) do
      nil -> {:error, :history_unavailable}
      history -> {:ok, history}
    end
  end

  def activate(dir, history), do: :persistent_term.put({__MODULE__, :history, dir}, history)

  def read(dir) do
    with {:ok, metadata} <- File.read(Path.join(dir, "meta.json")),
         {:ok, meta} <- Jason.decode(metadata),
         paths = dir |> Path.join("events/*.ndjson") |> Path.wildcard(),
         {:ok, events} <- read_events(paths),
         :ok <- verify_events(meta, paths, events) do
      {:ok, index(meta, paths, events)}
    end
  end

  def latest do
    with {:ok, _} <- Application.ensure_all_started(:req),
         {:ok, releases} when is_list(releases) <-
           fetch(@api, api_options(params: [per_page: 100, page: 1])),
         {:ok, {meta_url, archive_url}} <- latest_assets(releases),
         {:ok, bytes} when is_binary(bytes) <- fetch(meta_url, decode_body: false),
         {:ok, %{"to_snapshot_id" => id} = meta} when is_binary(id) and id != "" <-
           Jason.decode(bytes) do
      {:ok, {meta, archive_url}}
    else
      {:error, %Jason.DecodeError{}} -> {:error, :invalid_history_release}
      {:ok, _invalid} -> {:error, :invalid_history_release}
      error -> error
    end
  end

  def stage({meta, archive_url}, dir) do
    with {:ok, archive} when is_binary(archive) <- fetch(archive_url, decode_body: false),
         {:ok, files} <- :erl_tar.extract({:binary, archive}, [:compressed, :memory]),
         :ok <- File.mkdir_p(Path.join(dir, "events")),
         :ok <- write_files(files, dir),
         {:ok, history} <- read(dir),
         :ok <- verify_release(meta, history) do
      {:ok, history}
    else
      {:ok, _invalid} -> {:error, :invalid_history_archive}
      error -> error
    end
  end

  defp latest_assets(releases) do
    releases
    |> Enum.filter(fn release ->
      is_binary(release["tag_name"]) and
        String.starts_with?(release["tag_name"], @tag <> "-") and release["draft"] != true
    end)
    |> Enum.sort_by(&{&1["published_at"], &1["created_at"], &1["tag_name"]}, :desc)
    |> Enum.find_value(&asset_pair/1)
    |> case do
      nil -> older_assets(releases)
      pair -> {:ok, pair}
    end
  end

  defp older_assets(releases) do
    case fetch(@api <> "/tags/" <> @tag, api_options([])) do
      {:ok, release} -> find_legacy_assets([release | releases])
      {:error, :not_found} -> find_legacy_assets(releases)
      error -> error
    end
  end

  defp find_legacy_assets(releases) do
    Enum.find_value(releases, {:error, :not_found}, fn
      %{"tag_name" => "history-" <> _, "assets" => assets} = release when is_list(assets) ->
        urls = Map.new(assets, &{&1["name"], &1["browser_download_url"]})

        case asset_pair(release) || {urls["history-meta.json"], urls["history.tar.gz"]} do
          {meta, archive} when is_binary(meta) and is_binary(archive) -> {:ok, {meta, archive}}
          _ -> nil
        end

      _ ->
        nil
    end)
  end

  defp asset_pair(%{"assets" => assets}) when is_list(assets) do
    urls = Map.new(assets, &{&1["name"], &1["browser_download_url"]})

    urls
    |> Map.keys()
    |> Enum.filter(&is_binary/1)
    |> Enum.sort(:desc)
    |> Enum.find_value(fn
      "history-meta-" <> name = meta_name ->
        if String.ends_with?(name, ".json") do
          archive_name = "history-" <> String.replace_suffix(name, ".json", ".tar.gz")

          case {urls[meta_name], urls[archive_name]} do
            {meta, archive} when is_binary(meta) and is_binary(archive) -> {meta, archive}
            _ -> nil
          end
        end

      _ ->
        nil
    end)
  end

  defp asset_pair(_), do: nil

  defp fetch(url, opts) do
    case Req.get(url, Keyword.merge(opts, RuntimeConfig.get(:history_http_options, []))) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      {:ok, %{status: 404}} -> {:error, :not_found}
      {:ok, %{status: status, body: body}} -> {:error, {:http_status, status, body}}
      {:error, _reason} = error -> error
    end
  end

  defp api_options(opts) do
    opts =
      Keyword.put(opts, :headers,
        accept: "application/vnd.github+json",
        "x-github-api-version": "2022-11-28"
      )

    case System.get_env("GH_TOKEN") || System.get_env("GITHUB_TOKEN") do
      nil -> opts
      token -> Keyword.put(opts, :auth, {:bearer, token})
    end
  end

  defp write_files(files, dir) do
    Enum.reduce_while(files, :ok, fn {path, bytes}, :ok ->
      path = path |> List.to_string() |> String.replace_prefix("./", "")

      result =
        if path == "meta.json" or Regex.match?(~r/\Aevents\/\d{4}\.ndjson\z/, path),
          do: File.write(Path.join(dir, path), bytes),
          else: :ok

      if result == :ok, do: {:cont, :ok}, else: {:halt, result}
    end)
  end

  defp verify_release(remote, %{meta: local, years: years}) do
    if remote["to_snapshot_id"] == local["to_snapshot_id"] and
         (is_nil(remote["event_count"]) or remote["event_count"] == event_count(local)) and
         (is_nil(remote["year_files"]) or remote["year_files"] == years) do
      :ok
    else
      {:error, :history_release_mismatch}
    end
  end

  defp read_events(paths) do
    paths
    |> Stream.flat_map(&File.stream!/1)
    |> Enum.reduce_while({:ok, []}, fn line, {:ok, events} ->
      with {:ok, event} <- Jason.decode(line),
           {:ok, event} <- normalize_event(event) do
        entry = %{
          id: event["event_id"],
          at: event["captured_at"],
          key: event["model_key"],
          lineage: event["lineage_key"],
          payload: :erlang.term_to_binary(event, compressed: 1)
        }

        {:cont, {:ok, [entry | events]}}
      else
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  rescue
    error in [File.Error, IO.StreamError] -> {:error, error}
  end

  defp normalize_event(%{"event_id" => id, "type" => type, "captured_at" => at} = event)
       when is_binary(id) and id != "" and is_binary(type) and type != "" and is_binary(at) do
    key = event["model_key"] || model_key(event)
    lineage = event["lineage_key"] || key
    changes = Map.get(event, "changes", [])

    with 1 <- Map.get(event, "schema_version", 1),
         {provider, model_id} <- split_key(key),
         true <- event["provider"] in [nil, provider] and event["model_id"] in [nil, model_id],
         {_, _} <- split_key(lineage),
         true <- is_list(changes) and Enum.all?(changes, &is_map/1),
         {:ok, _, _} <- DateTime.from_iso8601(at) do
      {:ok, Map.merge(event, %{"model_key" => key, "lineage_key" => lineage})}
    else
      _ -> {:error, :invalid_history_event}
    end
  end

  defp normalize_event(_), do: {:error, :invalid_history_event}

  defp model_key(%{"provider" => provider, "model_id" => id})
       when is_binary(provider) and is_binary(id),
       do: provider <> ":" <> id

  defp model_key(_), do: nil

  defp split_key(key) when is_binary(key) do
    case String.split(key, ":", parts: 2) do
      [provider, id] when provider != "" and id != "" -> {provider, id}
      _ -> nil
    end
  end

  defp split_key(_), do: nil

  defp verify_events(%{"to_snapshot_id" => id} = meta, paths, events)
       when is_binary(id) and id != "" do
    count = length(events)
    years = Enum.map(paths, &Path.basename/1)

    if Map.get(meta, "schema_version", 1) == 1 and event_count(meta) === count and
         Map.get(meta, "event_count", count) === count and
         Map.get(meta, "year_files", years) == years and
         MapSet.size(MapSet.new(events, & &1.id)) == count do
      :ok
    else
      {:error, :invalid_history_metadata}
    end
  end

  defp verify_events(_meta, _paths, _events), do: {:error, :invalid_history_metadata}

  defp event_count(meta), do: meta["events_written"] || meta["event_count"]

  def take_events(payloads, count) do
    payloads |> Enum.take(count) |> Enum.map(&:erlang.binary_to_term(&1, [:safe]))
  end

  defp index(meta, paths, events) do
    events = Enum.sort_by(events, &{&1.at, &1.id})
    latest_model_events = Map.new(events, &{&1.key, &1.lineage})

    %{
      meta: meta,
      years: Enum.map(paths, &Path.basename/1),
      recent: Enum.reverse(Enum.map(events, & &1.payload)),
      timelines: Enum.group_by(events, & &1.lineage, & &1.payload),
      lineage: latest_model_events
    }
  end
end
