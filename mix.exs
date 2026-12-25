defmodule PetalBoilerplate.MixProject do
  use Mix.Project

  def project do
    {lockfile, catalog} = catalog_dependencies()

    [
      app: :petal_boilerplate,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      lockfile: lockfile,
      deps: deps() ++ catalog,
      listeners: [Phoenix.CodeReloader]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {PetalBoilerplate.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp catalog_dependencies do
    case System.get_env("LLMDB_CHECKOUT") do
      path when path in [nil, ""] ->
        {"mix.lock", [{:llm_db, "~> 2026.12.3"}]}

      path ->
        {"_build/llmdb-checkout.lock", [{:llm_db, path: path, override: true}]}
    end
  end

  defp deps do
    [
      # Phoenix core
      {:phoenix, "~> 1.8.3"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_view, "~> 1.1"},
      {:phoenix_live_dashboard, "~> 0.9.0"},
      {:plug_cowboy, "~> 2.5"},
      {:phoenix_seo, "~> 0.3"},

      # UI
      {:petal_components, "~> 4.0"},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       app: false,
       compile: false,
       sparse: "optimized"},
      {:image, "~> 1.2"},

      # Assets
      {:esbuild, "~> 0.9", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.3", runtime: Mix.env() == :dev},

      # HTTP & email
      {:finch, "~> 0.13"},
      {:req, "~> 0.7"},
      {:swoosh, "~> 1.5"},

      # Telemetry
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},

      # Utilities
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},

      # Editorial content
      {:nimble_publisher, "~> 2.0"},
      {:zoi, "~> 0.18"},

      # Domain
      {:exqlite, "~> 0.44.0"},

      # Agent protocols
      {:ex_mcp, "~> 1.8.1"},

      # Dev & test
      {:phoenix_live_reload, "~> 1.6", only: [:dev, :test]},
      {:floki, "~> 0.35", only: [:dev, :test]},
      {:jsv, "~> 0.29.0", only: :test},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:rename_project, "~> 0.1.0", only: :dev}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "assets.setup", "assets.build"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["tailwind default", "esbuild default"],
      "assets.deploy": ["tailwind default --minify", "esbuild default --minify", "phx.digest"]
    ]
  end
end
