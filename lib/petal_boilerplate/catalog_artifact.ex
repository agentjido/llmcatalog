defmodule PetalBoilerplate.CatalogArtifact do
  @moduledoc false

  @catalog {__MODULE__, :catalog}

  def load do
    revision = LLMDB.loaded_catalog_revision()
    providers = LLMDB.providers()

    catalog =
      Map.merge(revision, %{
        digest: Application.fetch_env!(:llm_db, :catalog_sha256),
        providers: providers,
        provider_ids: Map.new(providers, &{Atom.to_string(&1.id), &1.id}),
        models: LLMDB.models()
      })

    :persistent_term.put(@catalog, catalog)
    :ok
  rescue
    error in LLMDB.LoadError -> {:error, error.reason}
  end

  def models, do: :persistent_term.get(@catalog).models
  def providers, do: :persistent_term.get(@catalog).providers

  def revision do
    Map.take(:persistent_term.get(@catalog), [:snapshot_id, :generated_at, :digest])
  end

  def exact(provider, id) do
    case Map.fetch(:persistent_term.get(@catalog).provider_ids, provider) do
      {:ok, provider_id} ->
        case LLMDB.model(provider_id, id, match: :exact, catalog: :base, with_revision: true) do
          {:ok, model, revision} -> {:ok, model, revision.snapshot_id}
          {:error, _} = error -> error
        end

      :error ->
        {:error, :not_found}
    end
  end

  def model(spec) do
    with [provider, id] <- String.split(spec, ":", parts: 2) do
      case exact(provider, id) do
        {:ok, model, _revision} ->
          {:ok, model}

        {:error, :not_found} ->
          case Enum.find(
                 models(),
                 &(Atom.to_string(&1.provider) == provider and id in (&1.aliases || []))
               ) do
            nil -> {:error, :not_found}
            model -> {:ok, model}
          end

        {:error, _} = error ->
          error
      end
    else
      _ -> {:error, :not_found}
    end
  end
end
