defmodule PetalBoilerplate.HistorySmokeTest do
  use ExUnit.Case, async: false
  alias PetalBoilerplate.History

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    history_dir = Path.join(tmp_dir, "runtime")
    previous_dir = System.get_env("LLMDB_HISTORY_DIR")
    previous_bundle = Application.fetch_env(:petal_boilerplate, :bundled_history_dir)
    previous_req = Req.default_options()

    System.put_env("LLMDB_HISTORY_DIR", history_dir)
    Application.put_env(:petal_boilerplate, :bundled_history_dir, Path.join(tmp_dir, "absent"))

    on_exit(fn ->
      if previous_dir,
        do: System.put_env("LLMDB_HISTORY_DIR", previous_dir),
        else: System.delete_env("LLMDB_HISTORY_DIR")

      restore_env(:petal_boilerplate, :bundled_history_dir, previous_bundle)
      Req.default_options(previous_req)
    end)

    %{history_dir: history_dir}
  end

  defp restore_env(app, key, {:ok, value}), do: Application.put_env(app, key, value)
  defp restore_env(app, key, :error), do: Application.delete_env(app, key)

  defp rate_limited(conn) do
    conn
    |> Plug.Conn.put_status(403)
    |> Req.Test.json(%{"message" => "API rate limit exceeded"})
  end

  test "missing history remains an error when GitHub is rate limited" do
    Req.default_options(plug: &rate_limited/1)

    assert {:error, {:http_status, 403, _}} =
             History.configure_runtime_bundle()

    refute History.available?()
  end

  test "runtime history artifacts install from a verified archive" do
    Req.default_options(plug: &history_response/1)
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

  test "invalid metadata cannot install a history archive" do
    Req.default_options(
      plug: fn
        %{host: "history.test", request_path: "/meta"} = conn ->
          Plug.Conn.send_resp(conn, 200, "invalid JSON")

        conn ->
          history_response(conn)
      end
    )

    assert {:error, :invalid_history_release} = History.configure_runtime_bundle()
    refute History.available?()
  end

  test "a mismatched archive leaves the verified checkpoint available" do
    Req.default_options(plug: &history_response/1)
    assert :ok = History.configure_runtime_bundle()

    Req.default_options(
      plug: fn
        %{host: "history.test", request_path: "/meta"} = conn ->
          Req.Test.json(conn, Map.put(history_meta(), "to_snapshot_id", "different-snapshot"))

        conn ->
          history_response(conn)
      end
    )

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
