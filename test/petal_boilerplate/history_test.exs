defmodule PetalBoilerplate.HistoryTest do
  use ExUnit.Case, async: true

  alias PetalBoilerplate.History
  alias PetalBoilerplate.RuntimeConfig

  setup do
    root =
      Path.join(
        System.tmp_dir!(),
        "petal_boilerplate_history_test_#{System.unique_integer([:positive])}"
      )

    bundled_dir = Path.join(root, "bundled")
    history_dir = Path.join([root, "missing", "nested", "runtime"])

    File.mkdir_p!(bundled_dir)

    File.write!(
      Path.join(bundled_dir, "meta.json"),
      Jason.encode!(%{"to_snapshot_id" => "test", "events_written" => 0})
    )

    RuntimeConfig.put_override(:history_dir, history_dir)
    RuntimeConfig.put_override(:bundled_history_dir, bundled_dir)

    on_exit(fn -> File.rm_rf(root) end)

    %{bundled_dir: bundled_dir, history_dir: history_dir}
  end

  test "seeds an unavailable runtime directory from the bundled history", %{
    bundled_dir: bundled_dir,
    history_dir: history_dir
  } do
    assert history_dir == History.configure_runtime_directory()

    assert File.read!(Path.join(history_dir, "meta.json")) ==
             File.read!(Path.join(bundled_dir, "meta.json"))
  end

  test "preserves an existing runtime history bundle", %{history_dir: history_dir} do
    File.mkdir_p!(history_dir)

    File.write!(
      Path.join(history_dir, "meta.json"),
      Jason.encode!(%{"to_snapshot_id" => "newer", "events_written" => 0})
    )

    assert history_dir == History.configure_runtime_directory()

    assert %{"to_snapshot_id" => "newer"} =
             history_dir |> Path.join("meta.json") |> File.read!() |> Jason.decode!()
  end
end
