defmodule PetalBoilerplate.CatalogArtifactReloadTest do
  # Reloads the process-wide packaged catalog with a changed checksum.
  use ExUnit.Case, async: false

  alias PetalBoilerplate.CatalogArtifact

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
