defmodule PetalBoilerplate.RuntimeConfig do
  @moduledoc """
  Reads `:petal_boilerplate` application settings at runtime.

  When `:runtime_config_overrides` is set at compile time (test builds only), a
  setting put with `put_override/2` applies to the calling process and to the
  processes it starts, such as LiveViews and tasks. Async tests then change a
  setting without changing it for every other test.
  """

  if Application.compile_env(:petal_boilerplate, :runtime_config_overrides, false) do
    def get(key, default \\ nil) do
      case override([self() | Process.get(:"$callers", [])], key) do
        {:ok, value} -> value
        :error -> Application.get_env(:petal_boilerplate, key, default)
      end
    end

    @doc "Overrides `key` for the calling process and the processes it starts."
    def put_override(key, value) do
      Process.put({__MODULE__, key}, value)
      :ok
    end

    defp override([], _key), do: :error

    defp override([pid | callers], key) do
      with {:dictionary, dictionary} <- Process.info(pid, :dictionary),
           {_key, value} <- List.keyfind(dictionary, {__MODULE__, key}, 0) do
        {:ok, value}
      else
        _ -> override(callers, key)
      end
    end
  else
    def get(key, default \\ nil), do: Application.get_env(:petal_boilerplate, key, default)
  end
end
