import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/petal_boilerplate start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :petal_boilerplate, PetalBoilerplateWeb.Endpoint, server: true
end

if dir = System.get_env("LLMDB_CATALOG_DIR") do
  config :petal_boilerplate, :catalog_artifact_dir, Path.expand(dir)
end

if path = System.get_env("CATALOG_SQLITE_PATH") do
  mode =
    case System.get_env("CATALOG_SQLITE_MODE", "history") do
      "history" -> :history
      "history_and_exact" -> :history_and_exact
      value -> raise "Invalid CATALOG_SQLITE_MODE: #{inspect(value)}"
    end

  config :petal_boilerplate,
         :catalog_sqlite,
         {path, System.get_env("CATALOG_SQLITE_MANIFEST", path <> ".manifest.json"), mode}
end

if config_env() != :test do
  seo_indexing_enabled =
    System.get_env("SEO_INDEXING_ENABLED", "false")
    |> String.downcase()
    |> then(&(&1 in ["true", "1", "yes"]))

  analytics_enabled =
    System.get_env("ENABLE_ANALYTICS", "false")
    |> String.trim()
    |> String.downcase()
    |> then(&(&1 in ["true", "1", "yes"]))

  trending_ranks_enabled =
    System.get_env("TRENDING_RANKS_ENABLED", "true")
    |> String.trim()
    |> String.downcase()
    |> then(&(&1 in ["true", "1", "yes"]))

  trending_refresh_hours =
    case Integer.parse(System.get_env("TRENDING_REFRESH_HOURS", "6")) do
      {hours, ""} when hours > 0 -> hours
      _ -> 6
    end

  config :petal_boilerplate,
    canonical_host: System.get_env("CANONICAL_HOST"),
    seo_indexing_enabled: seo_indexing_enabled,
    # Trust Fly-Client-IP only on Fly. The resolver verifies Cloudflare before it
    # uses CF-Connecting-IP for a request that passed through both proxies.
    trusted_client_ip_header: if(System.get_env("FLY_APP_NAME"), do: "fly-client-ip"),
    # Keep this false or unset in local and staging environments.
    enable_analytics: analytics_enabled

  config :petal_boilerplate, PetalBoilerplate.Catalog.Trending,
    enabled: trending_ranks_enabled,
    refresh_interval_ms: :timer.hours(trending_refresh_hours)
end

if config_env() == :prod do
  # Database disabled - no DATABASE_URL needed
  # database_url =
  #   System.get_env("DATABASE_URL") ||
  #     raise """
  #     environment variable DATABASE_URL is missing.
  #     For example: ecto://USER:PASS@HOST/DATABASE
  #     """

  # maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  # config :petal_boilerplate, PetalBoilerplate.Repo,
  #   # ssl: true,
  #   url: database_url,
  #   pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
  #   socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"
  port = String.to_integer(System.get_env("PORT") || "4000")

  mcp_hosts =
    [host, "llmcatalog.dev", "www.llmcatalog.dev", "llmdb.xyz", "www.llmdb.xyz"]
    |> Enum.uniq()

  config :petal_boilerplate, :mcp_transport,
    allowed_hosts: mcp_hosts,
    allowed_origins: Enum.map(mcp_hosts, &"https://#{&1}")

  config :petal_boilerplate, PetalBoilerplateWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://hexdocs.pm/plug_cowboy/Plug.Cowboy.html
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: port
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :petal_boilerplate, PetalBoilerplateWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your endpoint, ensuring
  # no data is ever sent via http, always redirecting to https:
  #
  #     config :petal_boilerplate, PetalBoilerplateWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Also, you may need to configure the Swoosh API client of your choice if you
  # are not using SMTP. Here is an example of the configuration:
  #
  #     config :petal_boilerplate, PetalBoilerplate.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # For this example you need include a HTTP client required by Swoosh API client.
  # Swoosh supports Hackney and Finch out of the box:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Hackney
  #
  # See https://hexdocs.pm/swoosh/Swoosh.html#module-installation for details.
end
