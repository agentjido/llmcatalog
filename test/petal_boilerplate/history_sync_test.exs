defmodule PetalBoilerplate.HistorySyncTest do
  use ExUnit.Case, async: true

  alias PetalBoilerplate.HistorySync

  defmodule HistorySuccessStub do
    def configure_runtime_bundle do
      send(test_pid(), :history_synced)
      :ok
    end

    # HistorySync runs the stub in a task started by the test process.
    defp test_pid, do: hd(Process.get(:"$callers"))
  end

  defmodule HistoryFailureStub do
    def configure_runtime_bundle do
      send(test_pid(), :history_sync_failed)
      {:error, :offline}
    end

    defp test_pid, do: hd(Process.get(:"$callers"))
  end

  defmodule HistoryRetryStub do
    def configure_runtime_bundle do
      attempt = Process.get(__MODULE__, 0) + 1
      Process.put(__MODULE__, attempt)
      send(test_pid(), {:history_sync_attempt, attempt})

      if attempt == 1, do: {:error, :offline}, else: :ok
    end

    defp test_pid, do: hd(Process.get(:"$callers"))
  end

  defmodule CatalogStub do
    def refresh_cache do
      send(test_pid(), :catalog_refreshed)
      :ok
    end

    defp test_pid, do: hd(Process.get(:"$callers"))
  end

  test "refreshes the catalog after a successful history sync" do
    {:ok, pid} =
      HistorySync.start_link(history_module: HistorySuccessStub, catalog_module: CatalogStub)

    assert_receive :history_synced
    assert_receive :catalog_refreshed
    assert is_pid(pid)
  end

  test "keeps the current catalog when history sync fails" do
    {:ok, pid} =
      HistorySync.start_link(
        history_module: HistoryFailureStub,
        catalog_module: CatalogStub,
        max_attempts: 1
      )

    ref = Process.monitor(pid)
    assert_receive :history_sync_failed
    assert_receive {:DOWN, ^ref, :process, ^pid, _reason}
    refute_received :catalog_refreshed
  end

  test "retries a transient history sync failure and refreshes after recovery" do
    {:ok, pid} =
      HistorySync.start_link(
        history_module: HistoryRetryStub,
        catalog_module: CatalogStub,
        retry_delay: 0,
        max_retry_delay: 0,
        max_attempts: 2
      )

    assert_receive {:history_sync_attempt, 1}
    assert_receive {:history_sync_attempt, 2}
    assert_receive :catalog_refreshed
    assert is_pid(pid)
  end
end
