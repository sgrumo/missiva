import Config

config :missiva,
  ecto_repos: [Missiva.Repo],
  generators: [timestamp_type: :utc_datetime, binary_id: true]

config :missiva, Oban,
  repo: Missiva.Repo,
  queues: [dispatch: 10],
  plugins: [Oban.Plugins.Pruner]

config :missiva, :channel_senders, %{}

config :missiva, :fallback_max_depth, 3

config :missiva, MissivaWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [json: MissivaWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Missiva.PubSub,
  live_view: [signing_salt: "8hHPku3H"]

config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

config :phoenix, :json_library, Jason

# esbuild
config :esbuild,
  version: "0.21.5",
  missiva: [
    args:
      ~w(js/app.js --bundle --target=es2017 --outdir=../priv/static/assets --external:/fonts/* --external:/images/*),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

# tailwind
config :tailwind,
  version: "3.4.13",
  missiva: [
    args: ~w(
      --config=tailwind.config.js
      --input=css/app.css
      --output=../priv/static/assets/app.css
    ),
    cd: Path.expand("../assets", __DIR__)
  ]

import_config "#{config_env()}.exs"
