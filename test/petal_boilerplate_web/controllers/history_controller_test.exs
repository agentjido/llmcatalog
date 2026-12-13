defmodule PetalBoilerplateWeb.HistoryControllerTest do
  use PetalBoilerplateWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias PetalBoilerplate.Catalog

  defmodule HistoryOkStub do
    def available?, do: true

    def meta do
      {:ok, PetalBoilerplateWeb.HistoryControllerTest.history_meta()}
    end

    def timeline(_provider, _model_id, _limit) do
      {:ok,
       [
         %{
           "schema_version" => 1,
           "type" => "changed",
           "captured_at" => "2026-02-01T00:00:00Z",
           "changes" => [
             %{"path" => "limits.context"},
             %{"path" => "cost.input"}
           ]
         }
       ]}
    end

    def recent(_limit) do
      {:ok,
       [
         %{
           "schema_version" => 1,
           "type" => "introduced",
           "captured_at" => "2026-02-01T00:00:00Z",
           "changes" => []
         }
       ]}
    end
  end

  defmodule HistoryUnavailableStub do
    def available?, do: false
    def meta, do: {:error, :history_unavailable}
    def timeline(_provider, _model_id, _limit), do: {:error, :history_unavailable}
    def recent(_limit), do: {:error, :history_unavailable}
  end

  defmodule HistoryEmptyStub do
    def available?, do: true

    def meta,
      do: {:ok, PetalBoilerplateWeb.HistoryControllerTest.history_meta("aaa1111", "bbb2222")}

    def timeline(_provider, _model_id, _limit), do: {:ok, []}
    def recent(_limit), do: {:ok, []}
  end

  defmodule HistoryInvalidLimitStub do
    def available?, do: true

    def meta,
      do: {:ok, PetalBoilerplateWeb.HistoryControllerTest.history_meta("aaa1111", "bbb2222")}

    def timeline(_provider, _model_id, _limit), do: {:error, :invalid_limit}
    def recent(_limit), do: {:error, :invalid_limit}
  end

  defmodule HistoryGenerationStub do
    def recent_with_meta(_limit), do: read_generation()
    def timeline_with_meta(_provider, _model_id, _limit), do: read_generation()

    defp read_generation do
      event = %{"type" => "removed", "snapshot_to" => "active-revision"}
      {:ok, [event], %{"to_snapshot_id" => "active-revision"}}
    end
  end

  setup do
    original_history_module = Application.get_env(:petal_boilerplate, :history_module)

    on_exit(fn ->
      if original_history_module do
        Application.put_env(:petal_boilerplate, :history_module, original_history_module)
      else
        Application.delete_env(:petal_boilerplate, :history_module)
      end
    end)

    :ok
  end

  test "GET /api/history/recent returns recent history contract", %{conn: conn} do
    Application.put_env(:petal_boilerplate, :history_module, HistoryOkStub)

    conn = get(conn, "/api/history/recent?limit=50")
    assert get_resp_header(conn, "x-robots-tag") == ["noindex"]

    assert %{
             "schema_version" => 1,
             "recent" => true,
             "events" => events,
             "meta" => %{
               "from_snapshot_id" =>
                 "1111111111111111111111111111111111111111111111111111111111111111",
               "to_snapshot_id" =>
                 "2222222222222222222222222222222222222222222222222222222222222222",
               "from_ref" => "1111111111111111111111111111111111111111111111111111111111111111",
               "to_ref" => "2222222222222222222222222222222222222222222222222222222222222222",
               "range_kind" => "snapshots",
               "generated_at" => "2026-02-27T00:00:00Z"
             }
           } = json_response(conn, 200)

    assert [%{"type" => "introduced"}] = events
  end

  test "GET /api/history/recent returns 400 for invalid limit", %{conn: conn} do
    Application.put_env(:petal_boilerplate, :history_module, HistoryInvalidLimitStub)

    conn = get(conn, "/api/history/recent?limit=bad")

    assert %{
             "error" => "invalid_limit",
             "code" => "invalid_limit",
             "status" => 400,
             "resolution" => resolution
           } = json_response(conn, 400)

    assert resolution =~ "1 through 1000"
    assert get_resp_header(conn, "content-type") |> hd() =~ "application/problem+json"
  end

  test "GET /api/history/recent returns 503 when history unavailable", %{conn: conn} do
    Application.put_env(:petal_boilerplate, :history_module, HistoryUnavailableStub)

    conn = get(conn, "/api/history/recent")

    assert %{"error" => "history_unavailable", "status" => 503, "detail" => detail} =
             json_response(conn, 503)

    assert detail =~ "temporarily unavailable"
  end

  test "GET /api/history/:provider/*id returns model history contract", %{conn: conn} do
    Application.put_env(:petal_boilerplate, :history_module, HistoryOkStub)

    conn = get(conn, "/api/history/openai/gpt-4o?limit=200")
    assert get_resp_header(conn, "x-robots-tag") == ["noindex"]

    assert %{
             "schema_version" => 1,
             "model_key" => "openai:gpt-4o",
             "events" => [%{"type" => "changed"}],
             "meta" => %{
               "from_snapshot_id" => _,
               "to_snapshot_id" => _,
               "range_kind" => "snapshots",
               "generated_at" => _
             }
           } = json_response(conn, 200)
  end

  test "GET /api/history/:provider/*id returns 404 for unknown model with no events", %{
    conn: conn
  } do
    Application.put_env(:petal_boilerplate, :history_module, HistoryEmptyStub)

    conn = get(conn, "/api/history/unknown_provider/missing-model")

    assert %{
             "error" => "model_not_found",
             "status" => 404,
             "model_key" => "unknown_provider:missing-model"
           } =
             json_response(conn, 404)
  end

  test "GET /api/history/:provider/*id returns 200 for known model even when events are empty", %{
    conn: conn
  } do
    Application.put_env(:petal_boilerplate, :history_module, HistoryEmptyStub)

    model = Catalog.list_all_models() |> List.first()
    provider = URI.encode(to_string(model.provider))
    model_id = encode_model_id(model.model_id)

    conn = get(conn, "/api/history/#{provider}/#{model_id}")

    assert %{"model_key" => _, "events" => []} = json_response(conn, 200)
  end

  test "GET /api/history/:provider/*id returns 400 for invalid limit", %{conn: conn} do
    Application.put_env(:petal_boilerplate, :history_module, HistoryInvalidLimitStub)

    conn = get(conn, "/api/history/openai/gpt-4o?limit=wat")

    assert %{"error" => "invalid_limit"} = json_response(conn, 400)
  end

  test "GET /api/history/:provider/*id returns 503 when history unavailable", %{conn: conn} do
    Application.put_env(:petal_boilerplate, :history_module, HistoryUnavailableStub)

    conn = get(conn, "/api/history/openai/gpt-4o")

    assert %{"error" => "history_unavailable"} = json_response(conn, 503)
  end

  test "returns events and metadata from the same generation for archived offers", %{conn: conn} do
    Application.put_env(:petal_boilerplate, :history_module, HistoryGenerationStub)

    for path <- ["/api/history/recent", "/api/history/archive/namespace/model:beta"] do
      assert %{
               "events" => [%{"type" => "removed", "snapshot_to" => revision}],
               "meta" => %{"to_snapshot_id" => revision}
             } = json_response(get(conn, path), 200)

      assert revision == "active-revision"
    end
  end

  test "request audit plug emits attribution for history paths" do
    previous_level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous_level) end)

    log =
      capture_log([level: :info], fn ->
        Plug.Test.conn(:get, "/api/history/recent?limit=50")
        |> put_req_header("user-agent", "ReqLLMTest/1.0")
        |> put_req_header("x-forwarded-for", "203.0.113.7")
        |> PetalBoilerplateWeb.Plug.RequestAudit.call([])
        |> send_resp(200, "")
      end)

    assert log =~ "request_audit"
    assert log =~ "/api/history/recent"
    assert log =~ "ReqLLMTest/1.0"
    assert log =~ "203.0.113.7"
  end

  defp encode_model_id(model_id) do
    model_id
    |> String.split("/")
    |> Enum.map(&URI.encode/1)
    |> Enum.join("/")
  end

  def history_meta(
        from_snapshot_id \\ "1111111111111111111111111111111111111111111111111111111111111111",
        to_snapshot_id \\ "2222222222222222222222222222222222222222222222222222222222222222"
      ) do
    %{
      "from_snapshot_id" => from_snapshot_id,
      "to_snapshot_id" => to_snapshot_id,
      "from_ref" => from_snapshot_id,
      "to_ref" => to_snapshot_id,
      "range_kind" => "snapshots",
      "generated_at" => "2026-02-27T00:00:00Z"
    }
  end
end
