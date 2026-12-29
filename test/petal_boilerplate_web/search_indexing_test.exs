defmodule PetalBoilerplateWeb.SearchIndexingTest do
  use PetalBoilerplateWeb.ConnCase, async: true

  alias PetalBoilerplate.RuntimeConfig

  test "disabled indexing adds headers, noindex metadata, and no canonical", %{conn: conn} do
    RuntimeConfig.put_override(:seo_indexing_enabled, false)

    conn = get(conn, "/")
    html = html_response(conn, 200)

    assert get_resp_header(conn, "x-robots-tag") == ["noindex, nofollow"]
    assert html =~ ~s(name="robots" content="noindex, nofollow")
    assert html =~ ~s(data-indexing-enabled="false")
    refute html =~ ~s(rel="canonical")
  end

  test "disabled indexing preserves noimageindex on social images", %{conn: conn} do
    RuntimeConfig.put_override(:seo_indexing_enabled, false)

    conn = get(conn, "/og/home.png")
    directives = get_resp_header(conn, "x-robots-tag") |> List.first()

    assert response(conn, 200)
    assert directives =~ "noindex"
    assert directives =~ "nofollow"
    assert directives =~ "noimageindex"
  end
end
