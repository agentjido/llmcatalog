defmodule PetalBoilerplate.CatalogTest do
  use ExUnit.Case, async: true

  import PetalBoilerplate.CatalogFixtures

  alias PetalBoilerplate.Catalog

  test "format_cost keeps fractional cents and at least two decimal places" do
    assert Catalog.format_cost(nil) == "N/A"
    assert Catalog.format_cost(0) == "$0.00"
    assert Catalog.format_cost(14) == "$14.00"
    assert Catalog.format_cost(1.5) == "$1.50"
    assert Catalog.format_cost(0.075) == "$0.075"
    assert Catalog.format_cost(0.00012) == "$0.00012"
    assert Catalog.format_cost(0.023057694) == "$0.023057694"
    assert Catalog.format_cost(1.7999999999999998) == "$1.80"
    assert Catalog.format_cost(1.0e-10) == "$1.0e-10"
  end

  test "direct lookup returns models by provider/model_id and dom id" do
    model = Catalog.list_all_models() |> List.first()
    model_dom_id = model.id
    model_id = model.model_id

    assert %{id: ^model_dom_id} = Catalog.get_model(to_string(model.provider), model_id)
    assert %{model_id: ^model_id} = Catalog.get_model_by_dom_id(model_dom_id)
  end

  test "analytics search values use an exact catalog allowlist" do
    provider = Catalog.list_providers() |> List.first()
    models = Catalog.list_all_models()

    search_key_counts =
      models
      |> Enum.flat_map(&[&1.name, &1.model_id])
      |> Enum.filter(&is_binary/1)
      |> Enum.frequencies_by(&String.downcase/1)

    model =
      Enum.find(models, fn
        %{name: name, model_id: id} when is_binary(name) and is_binary(id) ->
          search_key_counts[String.downcase(name)] == 1 and
            search_key_counts[String.downcase(id)] == 1

        _ ->
          false
      end)

    assert Catalog.analytics_search_value("  #{String.upcase(provider.name)}  ") ==
             "provider:#{provider.name}"

    assert Catalog.analytics_search_value(String.upcase(model.name)) == "model:#{model.name}"
    assert Catalog.analytics_search_value(model.model_id) == "model:#{model.name}"
    assert Catalog.analytics_search_value("private project launch") == "other"
    assert Catalog.analytics_search_value("  ") == "none"
  end

  test "query_models matches list_models plus paginate" do
    filters = Catalog.default_filters()
    sort = %{by: :recently_changed, dir: :desc}

    expected =
      Catalog.list_all_models()
      |> Catalog.list_models(filters, sort)
      |> Catalog.paginate(2)

    assert Catalog.query_models(filters, sort, 2) == expected
  end

  test "recently changed sort prioritizes recently changed models" do
    older = build_model("older", [:text], [:text]) |> Map.put(:__last_changed_epoch, 100)
    newer = build_model("newer", [:text], [:text]) |> Map.put(:__last_changed_epoch, 200)
    unchanged = build_model("unchanged", [:text], [:text]) |> Map.put(:__last_changed_epoch, nil)

    result =
      Catalog.list_models(
        [older, unchanged, newer],
        Catalog.default_filters(),
        %{by: :recently_changed, dir: :desc}
      )

    assert Enum.map(result, & &1.id) == ["newer", "older", "unchanged"]
  end

  test "list_models filters by required input and output modalities" do
    filters = %{
      Catalog.default_filters()
      | modalities_in: MapSet.new([:image, :audio]),
        modalities_out: MapSet.new([:audio])
    }

    models = [
      build_model("text-only", [:text], [:text]),
      build_model("image-to-text", [:text, :image], [:text]),
      build_model("multimodal-audio", [:text, :image, :audio], [:text, :audio])
    ]

    result = Catalog.list_models(models, filters, Catalog.default_sort())

    assert Enum.map(result, & &1.id) == ["multimodal-audio"]
  end

  test "enriched catalog exposes architecture and model size metadata" do
    models = Catalog.list_all_models()

    assert Enum.all?(models, &(&1.__architecture in [:dense, :moe, :unknown]))
    assert Enum.any?(models, &(&1.__architecture == :dense))
    assert Enum.any?(models, &(&1.__architecture == :moe))
    assert Enum.any?(models, &is_number(&1.__total_parameters))
    assert Enum.any?(models, &is_number(&1.__active_parameters))
    assert Enum.any?(models, &is_number(&1.__minimum_ram_gb))
    assert Enum.any?(models, &is_number(&1.__minimum_vram_gb))
  end

  test "list_models filters by architecture" do
    models = [
      build_model("dense", [:text], [:text]) |> Map.put(:__architecture, :dense),
      build_model("moe", [:text], [:text]) |> Map.put(:__architecture, :moe),
      build_model("unknown", [:text], [:text])
    ]

    filters = %{Catalog.default_filters() | architecture: :moe}
    assert models |> Catalog.list_models(filters, Catalog.default_sort()) |> ids() == ["moe"]

    filters = %{filters | architecture: :unknown}
    assert models |> Catalog.list_models(filters, Catalog.default_sort()) |> ids() == ["unknown"]
  end

  test "model size sorts keep missing values last in both directions" do
    for {sort_field, metadata_field} <- [
          total_parameters: :__total_parameters,
          active_parameters: :__active_parameters,
          minimum_ram_gb: :__minimum_ram_gb,
          minimum_vram_gb: :__minimum_vram_gb
        ] do
      models = [
        build_model("missing", [:text], [:text]),
        build_model("small", [:text], [:text]) |> Map.put(metadata_field, 2),
        build_model("large", [:text], [:text]) |> Map.put(metadata_field, 10)
      ]

      assert models
             |> Catalog.list_models(Catalog.default_filters(), %{by: sort_field, dir: :asc})
             |> ids() == ["small", "large", "missing"]

      assert models
             |> Catalog.list_models(Catalog.default_filters(), %{by: sort_field, dir: :desc})
             |> ids() == ["large", "small", "missing"]
    end
  end

  defp ids(models), do: Enum.map(models, & &1.id)
end
