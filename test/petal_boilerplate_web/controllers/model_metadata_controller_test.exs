defmodule PetalBoilerplateWeb.ModelMetadataControllerTest do
  use PetalBoilerplateWeb.ConnCase, async: true

  test "reads a slash-containing offer and returns its exact identity and snapshot", %{conn: conn} do
    conn = get(conn, "/api/v1/models/openrouter/openai/gpt-3.5-turbo-0613")

    assert %{
             "schema_version" => 1,
             "snapshot_id" => snapshot_id,
             "model" => %{"id" => "openai/gpt-3.5-turbo-0613", "provider" => "openrouter"} = model
           } = json_response(conn, 200)

    assert snapshot_id == PetalBoilerplate.CatalogArtifact.revision().snapshot_id
    refute Map.has_key?(model, "execution")
    refute Map.has_key?(model, "base_url")
  end

  test "serves an exact model even when another offer claims its ID as an alias", %{conn: conn} do
    conn = get(conn, "/api/v1/models/xai/grok-code-fast-1")

    assert %{"model" => %{"id" => "grok-code-fast-1", "provider" => "xai"}} =
             json_response(conn, 200)
  end

  test "returns a clear miss", %{conn: conn} do
    assert json_response(get(conn, "/api/v1/models/openai/no-such-model"), 404)
  end

  test "downloads the exact offer and serves its schema", %{conn: conn} do
    schema_url = "https://llmcatalog.dev/schemas/model/v1.json"
    schema = get(conn, "/schemas/model/v1.json")
    assert ["application/schema+json" <> _] = get_resp_header(schema, "content-type")

    assert %{"$id" => ^schema_url, "required" => required} =
             schema |> response(200) |> Jason.decode!()

    assert "$schema" in required

    file = get(conn, "/api/v1/models/amazon_bedrock/us.amazon.ergo-1.0?format=definition")

    assert [~s(attachment; filename="model.json")] = get_resp_header(file, "content-disposition")

    assert %{
             "$schema" => ^schema_url,
             "schema_version" => 1,
             "snapshot_id" => snapshot_id,
             "model" =>
               %{
                 "id" => "us.amazon.ergo-1.0",
                 "provider" => "amazon_bedrock",
                 "limits" => %{"context" => 1_000_000}
               } = model
           } = json_response(file, 200)

    assert snapshot_id == PetalBoilerplate.CatalogArtifact.revision().snapshot_id
    refute Map.has_key?(model, "base_url")
    refute Map.has_key?(model, "extra")

    slash_id = get(conn, "/api/v1/models/openrouter/openai/gpt-3.5-turbo-0613?format=definition")
    assert %{"model" => %{"id" => "openai/gpt-3.5-turbo-0613"}} = json_response(slash_id, 200)
  end
end
