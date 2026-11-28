defmodule PetalBoilerplate.HistorySmokeTest do
  use ExUnit.Case, async: false

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    history_dir = Path.join(tmp_dir, "runtime")
    previous_dir = System.get_env("LLMDB_HISTORY_DIR")
    previous_history = Application.fetch_env(:llm_db, :history_dir)
    previous_bundle = Application.fetch_env(:petal_boilerplate, :bundled_history_dir)
    previous_req = Req.default_options()

    System.put_env("LLMDB_HISTORY_DIR", history_dir)
    Application.put_env(:petal_boilerplate, :bundled_history_dir, Path.join(tmp_dir, "absent"))
    LLMDB.History.clear_cache()

    on_exit(fn ->
      if previous_dir,
        do: System.put_env("LLMDB_HISTORY_DIR", previous_dir),
        else: System.delete_env("LLMDB_HISTORY_DIR")

      restore_env(:llm_db, :history_dir, previous_history)
      restore_env(:petal_boilerplate, :bundled_history_dir, previous_bundle)
      Req.default_options(previous_req)
      LLMDB.History.clear_cache()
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
             PetalBoilerplate.History.configure_runtime_bundle()

    refute LLMDB.History.available?()
  end

  test "llm_db is pinned to a Hex release and runtime history artifacts are available" do
    Req.default_options(plug: &history_response/1)
    assert :ok = PetalBoilerplate.History.configure_runtime_bundle()

    lock = Mix.Dep.Lock.read()
    assert {:hex, :llm_db, version, _checksum, _managers, _deps, "hexpm", _hash} = lock[:llm_db]
    assert {:ok, _version} = Version.parse(version)

    meta_path = Path.join(PetalBoilerplate.History.history_dir(), "meta.json")
    assert File.exists?(meta_path)
    assert LLMDB.History.available?()
    assert {:ok, meta} = PetalBoilerplate.History.meta()
    assert is_binary(meta["generated_at"])
    assert meta["range_kind"] in ["commits", "snapshots"]
    assert is_binary(meta["from_ref"])
    assert is_binary(meta["to_ref"])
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
    Req.Test.json(conn, history_meta())
  end

  defp history_response(%{host: "history.test", request_path: "/archive"} = conn) do
    archive =
      Path.join(System.tmp_dir!(), "history-smoke-#{System.unique_integer([:positive])}.tar.gz")

    try do
      :ok =
        :erl_tar.create(
          String.to_charlist(archive),
          [{~c"meta.json", Jason.encode!(history_meta())}],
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
      "from_snapshot_id" => "previous-test-snapshot",
      "to_snapshot_id" => "current-test-snapshot"
    }
  end
end
