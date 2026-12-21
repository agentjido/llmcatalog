# Records which catalog the application loaded: mix run .agents/lib/catalog.exs OUT.json
# The application has already started, so a missing or invalid CDB fails before this runs.
# History stays a separate result because a healthy catalog can run without it.
alias PetalBoilerplate.{CatalogArtifact, History}

[out] = System.argv()
revision = CatalogArtifact.revision()

history =
  case History.meta() do
    {:ok, meta} ->
      %{available: true, to_ref: meta["to_ref"], generated_at: meta["generated_at"]}

    {:error, reason} ->
      %{available: false, reason: inspect(reason)}
  end

identity = %{
  snapshot_id: revision.snapshot_id,
  generated_at: revision.generated_at,
  cdb_sha256: Base.encode16(revision.digest, case: :lower),
  llm_db_version: to_string(Application.spec(:llm_db, :vsn)),
  providers: length(CatalogArtifact.providers()),
  models: length(CatalogArtifact.models()),
  history: history
}

File.write!(out, Jason.encode!(identity, pretty: true))

IO.puts(
  "catalog #{identity.snapshot_id} (llm_db #{identity.llm_db_version}, #{identity.models} models)"
)

IO.puts(
  "history #{if history.available, do: "available", else: "unavailable: #{history.reason}"}"
)
