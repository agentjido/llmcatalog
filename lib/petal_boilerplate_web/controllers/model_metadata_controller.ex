defmodule PetalBoilerplateWeb.ModelMetadataController do
  use PetalBoilerplateWeb, :controller

  alias PetalBoilerplate.CatalogSQLite
  alias PetalBoilerplateWeb.APIProblem
  alias PetalBoilerplateWeb.ModelDefinition

  @fields ~w(id provider name release_date last_updated knowledge limits cost pricing
             modalities capabilities tags deprecated retired lifecycle catalog_only aliases)a
  @json_fields Enum.map(@fields, &Atom.to_string/1)

  def show(conn, %{"provider" => provider, "id" => parts} = params) do
    id = Enum.join(parts, "/")
    format = if params["format"] == "definition", do: :definition, else: :metadata

    with true <- byte_size(provider) in 1..128 and byte_size(id) in 1..512,
         {:ok, model, snapshot_id} <- read_model(provider, id, format) do
      respond(put_resp_header(conn, "x-robots-tag", "noindex"), model, snapshot_id, format)
    else
      _ ->
        APIProblem.respond(
          conn,
          :not_found,
          "model_not_found",
          "No model has that provider and ID.",
          resolution: "Check the exact provider and model ID on the catalog home page."
        )
    end
  end

  def schema(conn, _params) do
    path = Application.app_dir(:petal_boilerplate, "priv/schemas/model-v1.json")

    conn
    |> put_resp_content_type("application/schema+json")
    |> send_file(200, path)
  end

  defp respond(conn, model, snapshot_id, :definition) do
    conn
    |> put_resp_header("content-disposition", ~s(attachment; filename="model.json"))
    |> put_resp_header("link", "<#{ModelDefinition.schema_url()}>; rel=\"describedby\"")
    |> json(ModelDefinition.project(model, snapshot_id))
  end

  defp respond(conn, model, snapshot_id, :metadata) do
    json(conn, %{schema_version: 1, snapshot_id: snapshot_id, model: model})
  end

  defp read_model(provider, id, :definition), do: read_loaded_model(provider, id)

  defp read_model(provider, id, :metadata) do
    case CatalogSQLite.exact(provider, id) do
      {:ok, model, snapshot_id} ->
        {:ok, Map.take(model, @json_fields), snapshot_id}

      {:error, :not_found} = error ->
        error

      _unavailable ->
        with {:ok, model, snapshot_id} <- read_loaded_model(provider, id) do
          {:ok, Map.take(model, @fields), snapshot_id}
        end
    end
  end

  defp read_loaded_model(provider, id) do
    with {:ok, provider_key} <- LLMDB.Spec.parse_provider(provider),
         ^provider <- Atom.to_string(provider_key),
         {:ok, model, snapshot_id} <- loaded_model_by_id(provider_key, id) do
      {:ok, model, snapshot_id}
    else
      _error -> {:error, :not_found}
    end
  end

  defp loaded_model_by_id(provider, id) do
    if function_exported?(LLMDB, :model, 3) do
      with {:ok, model, %{snapshot_id: snapshot_id}} <-
             apply(LLMDB, :model, [provider, id, [match: :exact, with_revision: true]]) do
        {:ok, model, snapshot_id}
      end
    else
      with %{meta: %{source_snapshot_id: snapshot_id}, models_by_key: models}
           when is_binary(snapshot_id) <- LLMDB.snapshot(),
           %LLMDB.Model{} = model <- Map.get(models, {provider, id}) do
        {:ok, model, snapshot_id}
      else
        _error -> {:error, :not_found}
      end
    end
  end
end
