defmodule PetalBoilerplate.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    with :ok <- PetalBoilerplate.CatalogArtifact.load() do
      start_supervisor()
    end
  end

  defp start_supervisor do
    PetalBoilerplate.History.configure_runtime_directory()

    # Pre-warm the model cache for fast initial load
    PetalBoilerplate.Catalog.init_cache()

    children =
      [
        # Start the Telemetry supervisor
        PetalBoilerplateWeb.Telemetry,
        # Start the Ecto repository
        # PetalBoilerplate.Repo,
        # Start the PubSub system
        {Phoenix.PubSub, name: PetalBoilerplate.PubSub},
        # Start Finch
        {Finch, name: PetalBoilerplate.Finch},
        # Enforce and describe the public API request quota
        PetalBoilerplateWeb.APIRateLimiter,
        {PetalBoilerplate.CatalogSQLite,
         Application.get_env(:petal_boilerplate, :catalog_sqlite)},
        # Refresh external model ranks without blocking page requests
        PetalBoilerplate.Catalog.Trending,
        # Start OG image cache (uses Image/libvips for SVG->PNG)
        PetalBoilerplate.OGImage,
        # Start the Endpoint (http/https)
        PetalBoilerplateWeb.Endpoint,
        history_sync_child()
      ]
      |> Enum.reject(&is_nil/1)

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: PetalBoilerplate.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    PetalBoilerplateWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp history_sync_child do
    if Application.get_env(:petal_boilerplate, :sync_history_on_start, true) do
      PetalBoilerplate.HistorySync
    end
  end
end
