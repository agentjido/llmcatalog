defmodule PetalBoilerplate.HistorySmokeTest do
  use ExUnit.Case, async: true
  alias PetalBoilerplate.History
  alias PetalBoilerplate.RuntimeConfig

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    # Unique per run: the in-memory history cache outlives the files in tmp_dir.
    history_dir = Path.join(tmp_dir, "runtime-#{System.unique_integer([:positive])}")
    RuntimeConfig.put_override(:history_dir, history_dir)
    RuntimeConfig.put_override(:bundled_history_dir, Path.join(tmp_dir, "absent"))
    %{history_dir: history_dir}
  end

  defp stub_http(plug), do: RuntimeConfig.put_override(:history_http_options, plug: plug)

  defp rate_limited(conn) do
    conn
    |> Plug.Conn.put_status(403)
    |> Req.Test.json(%{"message" => "API rate limit exceeded"})
  end

  @tag :capture_log
  test "missing history remains an error when GitHub is rate limited" do
    stub_http(&rate_limited/1)

    assert {:error, {:http_status, 403, _}} =
             History.configure_runtime_bundle()

    refute History.available?()
  end

  test "runtime history artifacts install from a verified archive" do
    stub_http(&history_response/1)
    assert :ok = History.configure_runtime_bundle()

    meta_path = Path.join(History.history_dir(), "meta.json")
    assert File.exists?(meta_path)
    assert History.available?()
    assert {:ok, meta} = History.meta()
    assert is_binary(meta["generated_at"])
    assert meta["range_kind"] in ["commits", "snapshots"]
    assert is_binary(meta["from_ref"])
    assert is_binary(meta["to_ref"])
    assert {:ok, [%{"event_id" => "renamed"}, %{"event_id" => "added"}]} = History.recent()

    assert {:ok, [%{"event_id" => "added"}, %{"event_id" => "renamed"}]} =
             History.timeline(:openai, "new-model")
  end

  test "sync reuses the verified bundled index for the same snapshot", %{
    tmp_dir: tmp_dir,
    history_dir: dir
  } do
    bundled = Path.join(tmp_dir, "bundled")
    File.mkdir_p!(Path.join(bundled, "events"))
    File.write!(Path.join(bundled, "meta.json"), Jason.encode!(history_meta()))
    File.write!(Path.join(bundled, "events/2026.ndjson"), history_events())
    RuntimeConfig.put_override(:bundled_history_dir, bundled)
    stub_http(&history_response/1)

    assert ^dir = History.configure_runtime_directory()
    assert {:ok, [event]} = History.recent(1)
    assert event["event_id"] == "renamed"

    path = Path.join(dir, "events/2026.ndjson")
    File.write!(path, String.replace(history_events(), "renamed", "changed"))
    assert :ok = History.configure_runtime_bundle()
    assert {:ok, [^event]} = History.timeline(:openai, "new-model", 1)
  end

  @tag :capture_log
  test "invalid metadata cannot install a history archive" do
    stub_http(fn
      %{host: "history.test", request_path: "/meta"} = conn ->
        Plug.Conn.send_resp(conn, 200, "invalid JSON")

      conn ->
        history_response(conn)
    end)

    assert {:error, :invalid_history_release} = History.configure_runtime_bundle()
    refute History.available?()
  end

  @tag :capture_log
  test "a mismatched archive leaves the verified checkpoint available" do
    stub_http(&history_response/1)
    assert :ok = History.configure_runtime_bundle()

    stub_http(fn
      %{host: "history.test", request_path: "/meta"} = conn ->
        Req.Test.json(conn, Map.put(history_meta(), "to_snapshot_id", "different-snapshot"))

      conn ->
        history_response(conn)
    end)

    assert {:error, :history_release_mismatch} = History.configure_runtime_bundle()
    assert {:ok, %{"to_snapshot_id" => "current-test-snapshot"}} = History.meta()
  end

  defp history_response(%{request_path: "/repos/agentjido/llmdb/releases"} = conn) do
    Req.Test.json(conn, [
      %{
        "tag_name" => "history-latest-20261128",
        "published_at" => "2026-11-28T00:00:00Z",
        "assets" => [
          %{
            "name" => "history-test.tar.gz",
            "browser_download_url" => "https://history.test/archive"
          },
          %{
            "name" => "history-meta-test.json",
            "browser_download_url" => "https://history.test/meta"
          }
        ]
      }
    ])
  end

  defp history_response(%{host: "history.test", request_path: "/meta"} = conn) do
    conn
    |> Plug.Conn.put_resp_content_type("application/octet-stream")
    |> Plug.Conn.send_resp(200, Jason.encode!(history_meta()))
  end

  defp history_response(%{host: "history.test", request_path: "/archive"} = conn) do
    archive =
      Path.join(System.tmp_dir!(), "history-smoke-#{System.unique_integer([:positive])}.tar.gz")

    try do
      :ok =
        :erl_tar.create(
          String.to_charlist(archive),
          [
            {~c"./meta.json", Jason.encode!(history_meta())},
            {~c"./events/2026.ndjson", history_events()}
          ],
          [:compressed]
        )

      Plug.Conn.send_resp(conn, 200, File.read!(archive))
    after
      File.rm(archive)
    end
  end

  defp history_meta do
    %{
      "generated_at" => "2026-11-28T00:00:00Z",
      "range_kind" => "snapshots",
      "events_written" => 2,
      "event_count" => 2,
      "year_files" => ["2026.ndjson"],
      "from_snapshot_id" => "previous-test-snapshot",
      "to_snapshot_id" => "current-test-snapshot"
    }
  end

  defp history_events do
    [
      %{
        "event_id" => "added",
        "type" => "model_added",
        "captured_at" => "2026-11-27T00:00:00Z",
        "model_key" => "openai:old-model"
      },
      %{
        "event_id" => "renamed",
        "type" => "model_updated",
        "captured_at" => "2026-11-28T00:00:00Z",
        "model_key" => "openai:new-model",
        "lineage_key" => "openai:old-model"
      }
    ]
    |> Enum.map_join(&[Jason.encode!(&1), "\n"])
  end
end
