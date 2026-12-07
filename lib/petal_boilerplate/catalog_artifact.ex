defmodule PetalBoilerplate.CatalogArtifact do
  @moduledoc false

  alias LLMDB.{Model, ModelJSON, Pricing, Provider}
  alias LLMDB.Generated.ProviderRegistry

  @catalog {__MODULE__, :catalog}
  @manifest "catalog-manifest.json"
  @asset "catalog-full.json"
  @origin "https://github.com/agentjido/llmdb/releases/download"
  @max_bytes 64_000_000

  def load do
    dir =
      Application.get_env(
        :petal_boilerplate,
        :catalog_artifact_dir,
        Application.app_dir(:petal_boilerplate, "priv/llm_db")
      )

    case File.read(Path.join(dir, @manifest)) do
      {:ok, raw} -> load_pinned(raw, dir)
      {:error, :enoent} -> load_without_manifest()
      {:error, reason} -> {:error, reason}
    end
  end

  defp load_without_manifest do
    if direct_release?(release_version()) do
      {:error, :missing_catalog_manifest}
    else
      load_packaged()
    end
  end

  def stage(dir, version, mode) when mode in [:new_pin, :existing_pin] do
    File.mkdir_p!(dir)

    with true <- Regex.match?(~r/\A\d{4}\.\d{1,2}\.\d+\z/, version),
         {:ok, raw} <- manifest_bytes(dir, version, mode),
         {:ok, manifest} <- parse_manifest(raw, version),
         {:ok, content} <- download(version, @asset, manifest["bytes"]),
         {:ok, document} <- verify(content, manifest),
         :ok <- validate_release(content, document, version),
         :ok <- write_atomic(Path.join(dir, @asset), content) do
      write_atomic(Path.join(dir, @manifest), raw)
    else
      false -> {:error, :invalid_release_version}
      error -> error
    end
  end

  defp load_pinned(raw, dir) do
    path = Path.join(dir, @asset)

    version = release_version()

    with {:ok, manifest} <- parse_manifest(raw, version),
         %{"bytes" => size, "snapshot_id" => id} <- manifest,
         {:ok, %{size: ^size}} <- File.stat(path),
         {:ok, content} <- File.read(path),
         {:ok, document} <- verify(content, manifest),
         {:ok, %{snapshot_id: ^id} = catalog} <- decode(document, path, version) do
      install(catalog, manifest["sha256"])
    else
      {:ok, _mismatch} -> {:error, :catalog_identity_mismatch}
      error -> error
    end
  end

  defp release_version, do: to_string(Application.spec(:llm_db, :vsn))

  defp direct_release?(version) do
    case Integer.parse(version) do
      {year, "." <> _rest} -> year >= 2027
      _ -> false
    end
  end

  defp validate_release(content, document, version) do
    decoded =
      if direct_release?(version),
        do: decode_release(document),
        else: apply(LLMDB.Snapshot, :decode, [content])

    with {:ok, _catalog} <- decoded, do: :ok
  end

  defp decode(document, path, version) do
    if direct_release?(version), do: decode_release(document), else: decode_legacy(path)
  end

  defp decode_legacy(path) do
    with {:ok, %{meta: meta}} <-
           apply(LLMDB, :load, [
             [snapshot_source: {:file, path}, allow: :all, deny: %{}, custom: %{}]
           ]) do
      {:ok,
       %{
         providers: LLMDB.providers(),
         models: LLMDB.models(),
         generated_at: meta.source_generated_at,
         snapshot_id: meta.source_snapshot_id
       }}
    end
  end

  defp decode_release(%{
         "schema_version" => 1,
         "version" => 2,
         "snapshot_id" => snapshot_id,
         "generated_at" => generated_at,
         "providers" => records
       })
       when is_binary(generated_at) and is_map(records) and map_size(records) > 0 do
    with {:ok, providers} <- map_records(records, &decode_provider/1) do
      {providers, offers} = Enum.unzip(providers)

      {:ok,
       %{
         providers: providers,
         models: List.flatten(offers),
         generated_at: generated_at,
         snapshot_id: snapshot_id
       }}
    end
  end

  defp decode_release(_document), do: {:error, :invalid_catalog_release}

  defp decode_provider({id, %{"id" => id, "models" => models} = attrs}) when is_map(models) do
    with {:ok, provider_id} <- ProviderRegistry.fetch(id),
         {:ok, provider} <-
           attrs
           |> Map.delete("models")
           |> then(&apply(ModelJSON, :atomize_known_keys, [&1]))
           |> Map.put(:id, provider_id)
           |> Provider.new(),
         {:ok, models} <- map_records(models, &decode_offer(&1, id, provider.pricing_defaults)) do
      {:ok, {provider, models}}
    else
      :error -> {:error, {:unknown_catalog_provider, id}}
      error -> error
    end
  end

  defp decode_provider({id, _attrs}), do: {:error, {:invalid_catalog_provider, id}}

  defp decode_offer({id, %{"id" => id} = attrs}, provider, defaults) do
    with {:ok, model} <- Model.new(Map.put_new(attrs, "provider", provider)),
         true <- to_string(model.provider) == provider do
      {:ok, apply(Pricing, :apply_offer_pricing, [model, defaults])}
    else
      _ -> {:error, {:invalid_catalog_offer, provider, id}}
    end
  end

  defp decode_offer({id, _attrs}, provider, _defaults),
    do: {:error, {:invalid_catalog_offer, provider, id}}

  defp map_records(records, decode) do
    Enum.reduce_while(records, {:ok, []}, fn entry, {:ok, acc} ->
      case decode.(entry) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp load_packaged do
    revision =
      if function_exported?(LLMDB, :loaded_catalog_revision, 0) do
        apply(LLMDB, :loaded_catalog_revision, [])
      else
        {:ok, %{meta: meta}} = apply(LLMDB, :load, [])
        %{snapshot_id: meta.source_snapshot_id, generated_at: meta.source_generated_at}
      end

    install(
      Map.merge(revision, %{models: LLMDB.models(), providers: LLMDB.providers()}),
      revision.snapshot_id
    )
  end

  defp install(catalog, digest) do
    models = Map.new(catalog.models, &{{Atom.to_string(&1.provider), &1.id}, &1})
    :persistent_term.put(@catalog, Map.merge(catalog, %{exact: models, digest: digest}))
    :ok
  end

  def models, do: :persistent_term.get(@catalog).models
  def providers, do: :persistent_term.get(@catalog).providers

  def revision do
    Map.take(:persistent_term.get(@catalog), [:snapshot_id, :generated_at, :digest])
  end

  def exact(provider, id) do
    %{exact: models, snapshot_id: revision} = :persistent_term.get(@catalog)

    case Map.fetch(models, {provider, id}) do
      {:ok, model} -> {:ok, model, revision}
      :error -> {:error, :not_found}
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
      end
    else
      _ -> {:error, :not_found}
    end
  end

  defp parse_manifest(raw, version) do
    with {:ok,
          %{
            "version" => 1,
            "release_version" => ^version,
            "asset" => @asset,
            "snapshot_id" => id,
            "bytes" => bytes,
            "sha256" => sha
          } = manifest} <- Jason.decode(raw),
         true <- is_integer(bytes) and bytes > 0 and bytes <= @max_bytes,
         true <- hex_digest?(id) and hex_digest?(sha) do
      {:ok, manifest}
    else
      _ -> {:error, :invalid_catalog_manifest}
    end
  end

  defp hex_digest?(value) do
    is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)
  end

  defp verify(content, %{"bytes" => size, "sha256" => digest, "snapshot_id" => id}) do
    if byte_size(content) == size and
         Base.encode16(:crypto.hash(:sha256, content), case: :lower) == digest do
      case Jason.decode(content) do
        {:ok, %{"snapshot_id" => ^id} = document} -> {:ok, document}
        _ -> {:error, :catalog_identity_mismatch}
      end
    else
      {:error, :catalog_digest_mismatch}
    end
  end

  defp manifest_bytes(dir, _version, :existing_pin), do: File.read(Path.join(dir, @manifest))
  defp manifest_bytes(_dir, version, :new_pin), do: download(version, @manifest, 4_096)

  defp download(version, asset, limit) do
    args = [
      "--fail",
      "--silent",
      "--show-error",
      "--location",
      "--proto",
      "=https",
      "--proto-redir",
      "=https",
      "--max-time",
      "60",
      "--max-filesize",
      Integer.to_string(limit),
      "#{@origin}/#{version}/#{asset}"
    ]

    case System.cmd("curl", args) do
      {content, 0} -> {:ok, content}
      {_message, status} -> {:error, {:catalog_download_failed, asset, status}}
    end
  end

  defp write_atomic(path, content) do
    temporary = path <> ".tmp"
    with :ok <- File.write(temporary, content), do: File.rename(temporary, path)
  end
end
