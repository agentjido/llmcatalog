defmodule PetalBoilerplateWeb.Plug.RequestAuditTest do
  # Raises the global Logger level, which a process level cannot do.
  use PetalBoilerplateWeb.ConnCase, async: false

  import ExUnit.CaptureLog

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
end
