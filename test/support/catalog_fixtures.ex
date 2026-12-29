defmodule PetalBoilerplate.CatalogFixtures do
  @moduledoc "Builds enriched catalog models for sort and filter tests."

  def build_model(id, input_modalities, output_modalities) do
    %{
      id: id,
      model_id: id,
      model: id,
      name: id,
      provider: :test_provider,
      deprecated: false,
      catalog_only: false,
      release_date: nil,
      __provider_str: "test_provider",
      __search: id,
      __allowed?: true,
      __caps: MapSet.new(),
      __in: MapSet.new(input_modalities),
      __out: MapSet.new(output_modalities),
      __architecture: :unknown,
      __context: 0,
      __output: 0,
      __cost_in: 0.0,
      __cost_out: 0.0,
      __total_parameters: nil,
      __active_parameters: nil,
      __minimum_ram_gb: nil,
      __minimum_vram_gb: nil
    }
  end
end
