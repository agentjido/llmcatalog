defmodule PetalBoilerplateWeb.PlausibleLayoutTest do
  use PetalBoilerplateWeb.ConnCase, async: true

  alias PetalBoilerplate.RuntimeConfig

  setup do
    RuntimeConfig.put_override(:enable_analytics, true)
  end

  test "loads Plausible through first-party paths", %{conn: conn} do
    html = conn |> get("/") |> html_response(200)

    assert html =~ ~s(src="/_q/s.js")
    assert html =~ ~s|plausible.init({endpoint: "/_q/e"})|
    refute html =~ "https://plausible.io/js/"
    refute html =~ "https://plausible.io/api/event"
  end
end
