# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :yap, :scopes,
  user: [
    default: true,
    module: Yap.Users.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :binary_id,
    schema_table: :users,
    test_data_fixture: Yap.UsersFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

config :yap,
  ecto_repos: [Yap.Repo],
  generators: [timestamp_type: :utc_datetime_usec, binary_id: true]

# Minimum password-login response time. Set above the high-percentile duration
# of login on the deployment hardware, including the most expensive stored bcrypt hash.
config :yap, :password_check_min_ms, 250

# Configure the endpoint
config :yap, YapWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: YapWeb.ErrorHTML, json: YapWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Yap.PubSub,
  live_view: [signing_salt: "uuXL5OtN"]

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :yap, Yap.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.28.1",
  yap: [
    args:
      ~w(js/app.js css/main.css --bundle --target=esnext --outdir=../priv/static/assets --loader:.svg=dataurl --loader:.png=dataurl --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use standard library for JSON parsing in Phoenix
config :phoenix, :json_library, JSON
config :phoenix, :filter_parameters, ~w(password token notes equipment rolls name route item list action query)

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
