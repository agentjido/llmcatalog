defmodule PetalBoilerplate.CatalogArtifactTest do
  use ExUnit.Case, async: false

  alias PetalBoilerplate.CatalogArtifact

  test "browse and exact lookups use the same packaged revision" do
    revision = LLMDB.loaded_catalog_revision()
    assert Map.drop(CatalogArtifact.revision(), [:digest]) == revision
    assert CatalogArtifact.providers() == LLMDB.providers()
    assert CatalogArtifact.models() == LLMDB.models()

    snapshot_id = revision.snapshot_id

    for model <- CatalogArtifact.models() do
      assert {:ok, ^model, ^snapshot_id} =
               CatalogArtifact.exact(Atom.to_string(model.provider), model.id)
    end
  end

  test "the MCP lookup accepts aliases but the exact API does not" do
    assert {:error, :not_found} = CatalogArtifact.exact("albert", "openai/whisper-large-v3")

    assert {:ok, %{provider: :albert, id: "whisper-large-v3"}} =
             CatalogArtifact.model("albert:openai/whisper-large-v3")
  end

  test "unknown providers do not create atoms" do
    provider = "unknown-#{System.unique_integer([:positive])}"
    assert {:error, :not_found} = CatalogArtifact.exact(provider, "unknown")
    assert_raise ArgumentError, fn -> String.to_existing_atom(provider) end
  end

  test "a rejected CDB does not replace the active catalog" do
    digest = Application.fetch_env!(:llm_db, :catalog_sha256)
    revision = CatalogArtifact.revision()
    models = CatalogArtifact.models()

    try do
      Application.put_env(:llm_db, :catalog_sha256, <<0::256>>)
      LLMDB.PackagedLookup.clear()
      assert {:error, :catalog_checksum} = CatalogArtifact.load()
      assert CatalogArtifact.revision() == revision
      assert CatalogArtifact.models() == models
    after
      Application.put_env(:llm_db, :catalog_sha256, digest)
      LLMDB.PackagedLookup.clear()
    end
  end
end
