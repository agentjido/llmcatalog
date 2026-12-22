defmodule PetalBoilerplateWeb.ModelMetadataControllerTest do
  use PetalBoilerplateWeb.ConnCase, async: true

  test "reads a slash-containing offer and returns its exact identity and snapshot", %{conn: conn} do
    conn = get(conn, "/api/v1/models/openrouter/openai/gpt-5.4")

    assert %{
             "schema_version" => 1,
             "snapshot_id" => snapshot_id,
             "model" => %{"id" => "openai/gpt-5.4", "provider" => "openrouter"} = model
           } = json_response(conn, 200)

    assert snapshot_id == PetalBoilerplate.CatalogArtifact.revision().snapshot_id
    refute Map.has_key?(model, "execution")
    refute Map.has_key?(model, "base_url")
  end

  test "each Helium offer matches its own packaged limits and prices", %{conn: conn} do
    id = "gemini-helium"

    for provider <- [:google, :google_vertex] do
      assert {:ok, offer, revision} =
               LLMDB.model(provider, id, match: :exact, catalog: :base, with_revision: true)

      name = Atom.to_string(provider)
      browse = PetalBoilerplate.Catalog.get_model(name, id)
      assert browse.provider == provider
      assert browse.model_id == id
      assert browse.limits == offer.limits
      assert browse.cost == offer.cost
      assert browse.pricing == offer.pricing
      assert is_integer(offer.limits.context) and offer.limits.context > 0
      assert is_number(offer.cost.input) and is_number(offer.cost.output)
      assert [_ | _] = offer.pricing.components

      path = "/api/v1/models/#{name}/#{id}"

      assert %{"snapshot_id" => snapshot, "model" => %{"id" => ^id, "provider" => ^name} = model} =
               json_response(get(conn, path), 200)

      assert snapshot == revision.snapshot_id

      expected =
        offer |> Map.take([:limits, :cost, :pricing]) |> Jason.encode!() |> Jason.decode!()

      assert Map.take(model, ~w(limits cost pricing)) == expected
    end
  end

  test "serves an exact model even when another offer claims its ID as an alias", %{conn: conn} do
    conn = get(conn, "/api/v1/models/xai/grok-code-fast-1")

    assert %{"model" => %{"id" => "grok-code-fast-1", "provider" => "xai"}} =
             json_response(conn, 200)
  end

  test "keeps exact IDs and status in downloaded definitions", %{conn: conn} do
    for {provider, id, fields} <- [
          {"openai", "gpt-6.3-astra", %{"provider_model_id" => "gpt-6.3-astra"}},
          {"amazon_bedrock", "amazon.nova-sonic-v1:0", %{"retired" => true}},
          {"302ai", "MiniMax-M1", %{"catalog_only" => true}}
        ] do
      path = PetalBoilerplateWeb.PublicRoutes.model_definition_path(provider, id)

      assert %{"model" => %{"provider" => ^provider, "id" => ^id} = model} =
               json_response(get(conn, path), 200)

      assert Map.take(model, Map.keys(fields)) == fields
    end

    assert json_response(get(conn, "/api/v1/models/openai/unknown?format=definition"), 404)
  end

  test "definition links preserve spaces when an offer leaves the catalog", %{conn: conn} do
    # The locked release includes this ID. Newer catalogs can omit it.
    id = "Claude Haiku 5.5"
    path = PetalBoilerplateWeb.PublicRoutes.model_definition_path("moneo", id)
    assert path == "/api/v1/models/moneo/Claude%20Haiku%205.5?format=definition"

    conn = get(conn, path)
    assert %{"provider" => "moneo", "id" => [^id]} = conn.path_params

    if Enum.any?(LLMDB.models(:moneo), &(&1.id == id)) do
      assert %{"model" => %{"provider" => "moneo", "id" => ^id}} = json_response(conn, 200)
    else
      assert %{"code" => "model_not_found"} = json_response(conn, 404)
    end
  end

  @tag timeout: 120_000
  test "every downloadable definition satisfies the published schema" do
    schema = "priv/schemas/model-v1.json" |> File.read!() |> Jason.decode!() |> JSV.build!()
    revision = PetalBoilerplate.CatalogArtifact.revision().snapshot_id
    models = PetalBoilerplate.CatalogArtifact.models()
    assert models != []

    for model <- models do
      document =
        model
        |> PetalBoilerplateWeb.ModelDefinition.project(revision)
        |> Jason.encode!()
        |> Jason.decode!()

      assert {:ok, _} = JSV.validate(document, schema)
    end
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

    slash_id = get(conn, "/api/v1/models/openrouter/openai/gpt-5.4?format=definition")
    assert %{"model" => %{"id" => "openai/gpt-5.4"}} = json_response(slash_id, 200)
  end
end
