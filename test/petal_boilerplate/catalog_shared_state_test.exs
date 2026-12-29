defmodule PetalBoilerplate.CatalogSharedStateTest do
  # These tests replace the process-wide model cache and trending ranks.
  use ExUnit.Case, async: false

  import PetalBoilerplate.CatalogFixtures

  alias PetalBoilerplate.Catalog
  alias PetalBoilerplate.Catalog.Trending

  defmodule HistoryStub do
    def available?, do: true
    def meta, do: {:ok, %{}}
    def timeline(_provider, _model_id, _limit), do: {:ok, []}

    def recent(_limit) do
      {:ok, Application.get_env(:petal_boilerplate, :catalog_test_recent_events, [])}
    end
  end

  setup do
    on_exit(&Trending.reset/0)
  end

  test "list_all_models backfills history metadata for a stale cache" do
    original_history_module = Application.get_env(:petal_boilerplate, :history_module)

    on_exit(fn ->
      restore_env(:history_module, original_history_module)
      Application.delete_env(:petal_boilerplate, :catalog_test_recent_events)
      Catalog.refresh_cache()
    end)

    [target_model | _] = Catalog.list_all_models() |> Enum.take(3)

    captured_at =
      DateTime.utc_now()
      |> DateTime.add(-2 * 86_400, :second)
      |> DateTime.truncate(:second)
      |> DateTime.to_iso8601()

    stale_models =
      Catalog.list_all_models()
      |> Enum.take(3)
      |> Enum.map(fn model ->
        model
        |> Map.put(:__last_changed_at, nil)
        |> Map.put(:__last_changed_epoch, nil)
      end)

    Application.put_env(:petal_boilerplate, :history_module, HistoryStub)

    Application.put_env(:petal_boilerplate, :catalog_test_recent_events, [
      %{
        "model_key" => "#{target_model.provider}:#{target_model.model_id}",
        "captured_at" => captured_at,
        "type" => "changed",
        "changes" => [%{"path" => "limits.context"}]
      }
    ])

    :persistent_term.put({Catalog, :models}, stale_models)
    :persistent_term.put({Catalog, :model_count}, length(stale_models))

    refreshed_model =
      Catalog.list_all_models()
      |> Enum.find(fn model ->
        model.provider == target_model.provider and model.model_id == target_model.model_id
      end)

    assert refreshed_model.__last_changed_at == captured_at
    assert is_integer(refreshed_model.__last_changed_epoch)
  end

  test "trending sort combines usage, intelligence, and a release boost" do
    Trending.put_snapshot(%{
      popular: ["openai/gpt-established", "x-ai/grok-new"],
      intelligence: ["x-ai/grok-new", "openai/gpt-established"]
    })

    established = build_model("gpt-established", [:text], [:text])

    new_model =
      build_model("grok-new", [:text], [:text])
      |> Map.merge(%{
        provider: :xai,
        __provider_str: "xai",
        release_date: Date.utc_today() |> Date.to_iso8601()
      })

    result =
      Catalog.list_models(
        [established, new_model],
        Catalog.default_filters(),
        Catalog.default_sort()
      )

    assert Enum.map(result, & &1.model_id) == ["grok-new", "gpt-established"]
  end

  test "trending sort keeps the first-party route before a duplicate broker route" do
    Trending.put_snapshot(%{popular: ["x-ai/grok-4.6"]})

    official =
      build_model("grok-4.6", [:text], [:text])
      |> Map.merge(%{provider: :xai, __provider_str: "xai"})

    broker =
      build_model("x-ai/grok-4.6", [:text], [:text])
      |> Map.merge(%{provider: :broker, __provider_str: "broker"})

    result =
      Catalog.list_models([broker, official], Catalog.default_filters(), Catalog.default_sort())

    assert Enum.map(result, & &1.provider) == [:xai, :broker]
  end

  test "popular and newest sorts use their named data sources" do
    Trending.put_snapshot(%{popular: ["test-provider/older", "test-provider/newer"]})

    older =
      build_model("older", [:text], [:text])
      |> Map.put(:release_date, "2026-01-01")

    newer =
      build_model("newer", [:text], [:text])
      |> Map.put(:release_date, "2026-08-01")

    assert ["older", "newer"] ==
             [newer, older]
             |> Catalog.list_models(Catalog.default_filters(), %{by: :popular, dir: :desc})
             |> ids()

    assert ["newer", "older"] ==
             [older, newer]
             |> Catalog.list_models(Catalog.default_filters(), %{by: :newest, dir: :desc})
             |> ids()
  end

  defp restore_env(key, nil), do: Application.delete_env(:petal_boilerplate, key)
  defp restore_env(key, value), do: Application.put_env(:petal_boilerplate, key, value)
  defp ids(models), do: Enum.map(models, & &1.id)
end
