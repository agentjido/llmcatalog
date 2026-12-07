defmodule PetalBoilerplateWeb.ModelDefinition do
  @moduledoc false

  @schema_url "https://llmcatalog.dev/schemas/model/v1.json"
  @fields ~w(id provider provider_model_id name family aliases release_date last_updated
             knowledge limits modalities capabilities cost pricing lifecycle deprecated
             retired catalog_only tags execution)a
  @operation_fields ~w(supported family wire_protocol transport provider_model_id path)a

  def schema_url, do: @schema_url

  def project(model, snapshot_id) do
    model =
      model
      |> Map.take(@fields)
      |> Map.update(:cost, nil, &public_cost/1)
      |> Map.update(:pricing, nil, &public_pricing/1)
      |> Map.update(:execution, nil, &public_execution/1)
      |> remove_nil()

    %{
      "$schema" => @schema_url,
      "schema_version" => 1,
      "snapshot_id" => snapshot_id,
      "model" => model
    }
  end

  defp public_cost(cost) when is_map(cost) do
    Map.filter(cost, fn {_key, price} -> is_number(price) and price >= 0 end)
  end

  defp public_cost(_cost), do: nil

  defp public_pricing(%{components: components} = pricing) when is_list(components) do
    Map.put(pricing, :components, Enum.reject(components, &negative_rate?/1))
  end

  defp public_pricing(pricing), do: pricing

  defp negative_rate?(%{rate: rate}) when is_number(rate), do: rate < 0
  defp negative_rate?(_component), do: false

  defp public_execution(execution) when is_map(execution) do
    Map.new(execution, fn {operation, contract} ->
      {operation, if(is_map(contract), do: Map.take(contract, @operation_fields))}
    end)
  end

  defp public_execution(_execution), do: nil

  defp remove_nil(%_{} = value), do: value

  defp remove_nil(value) when is_map(value) do
    Map.new(for {key, item} <- value, item != nil, do: {key, remove_nil(item)})
  end

  defp remove_nil(value) when is_list(value), do: Enum.map(value, &remove_nil/1)
  defp remove_nil(value), do: value
end
